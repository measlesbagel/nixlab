# Boot-test check of kvm.nix (modules/vm-test.nix): verifies private DNS records
# over WireGuard and Caddy's admin-only access policy on KVM vhosts.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.homelab)
    lan
    kvm
    wireguard
    nodes
    ;

  kvmNodes = lib.filterAttrs (_: node: node.kvm != null) nodes;
  sampleHost = "elegans.${kvm.domain}";
  chilenseIp = nodes.chilense.ip;
  seladoniaIp = nodes.seladonia.ip;
  guestIp = "192.168.4.200";

  dig = lib.getExe' pkgs.dnsutils "dig";
  curl = lib.getExe pkgs.curl;
  testPeer = pkgs.writeShellApplication {
    name = "wg-test-peer";
    runtimeInputs = [
      pkgs.gawk
      pkgs.iproute2
      pkgs.wireguard-tools
    ];
    text = builtins.readFile ../scripts/wg-test-peer.sh;
  };
  peerIp = lib.concatStringsSep "." (lib.init (lib.splitString "." wireguard.address) ++ [ "254" ]);

  lookups = lib.concatLines (
    lib.mapAttrsToList
      (name: ip: ''[ "$(ip netns exec peer ${dig} +short @${wireguard.address} ${name})" = ${ip} ]'')
      (
        lib.mapAttrs' (name: _: lib.nameValuePair "${name}.${kvm.domain}" nodes.seladonia.ip) kvmNodes
        // lib.mapAttrs' (name: node: lib.nameValuePair "${name}-kvm.${lan.domain}" node.kvm.ip) kvmNodes
      )
  );
in
{
  homelab.vmTest.checks.kvm = ''
    with subtest("unbound resolves KVM proxy and direct names for WireGuard peers"):
        machine.succeed("[ -e /var/run/netns/peer ] || ${lib.getExe testPeer} ${peerIp}")
        machine.wait_until_succeeds(${builtins.toJSON lookups}, timeout=timedelta(minutes=1))

    with subtest("caddy gates KVM vhosts to WireGuard peers and chilense"):
        machine.wait_for_unit("caddy.service")
        machine.wait_for_open_port(443)

        # Allowed sources reach reverse_proxy and get 502 (no real KVM on the VM's LAN).
        machine.succeed(
            '[ "$(ip netns exec peer ${curl} -sk -o /dev/null -w %{http_code} --resolve ${sampleHost}:443:${wireguard.address} https://${sampleHost}/)" = 502 ]'
        )
        machine.succeed(
            "ip addr add ${chilenseIp}/32 dev lo",
            '[ "$(${curl} -sk -o /dev/null -w %{http_code} --interface ${chilenseIp} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 502 ]',
            "ip addr del ${chilenseIp}/32 dev lo",
        )

        # Untrusted LAN hosts and seladonia itself are refused with 403.
        machine.succeed(
            "ip addr add ${guestIp}/32 dev lo",
            '[ "$(${curl} -sk -o /dev/null -w %{http_code} --interface ${guestIp} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 403 ]',
            "ip addr del ${guestIp}/32 dev lo",
        )
        machine.succeed(
            "ip addr add ${seladoniaIp}/32 dev lo",
            '[ "$(${curl} -sk -o /dev/null -w %{http_code} --interface ${seladoniaIp} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 403 ]',
            "ip addr del ${seladoniaIp}/32 dev lo",
        )
  '';
}
