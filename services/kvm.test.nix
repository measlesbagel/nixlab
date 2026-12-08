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
  lanDeviceIp = "192.168.4.200";
  externalIp = "203.0.113.10"; # RFC 5737 TEST-NET-3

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

    with subtest("caddy gates KVM vhosts to WireGuard peers and the LAN"):
        machine.wait_for_unit("caddy.service")
        machine.wait_for_open_port(443)

        # WireGuard peers and LAN devices reach reverse_proxy and get 502 (no real KVM in the VM).
        machine.succeed(
            '[ "$(ip netns exec peer ${curl} -sk -o /dev/null -w %{http_code} --resolve ${sampleHost}:443:${wireguard.address} https://${sampleHost}/)" = 502 ]'
        )
        machine.succeed(
            "ip addr add ${chilenseIp}/32 dev lo",
            '[ "$(${curl} -sk -o /dev/null -w %{http_code} --interface ${chilenseIp} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 502 ]',
            "ip addr del ${chilenseIp}/32 dev lo",
        )
        machine.succeed(
            "ip addr add ${lanDeviceIp}/32 dev lo",
            '[ "$(${curl} -sk -o /dev/null -w %{http_code} --interface ${lanDeviceIp} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 502 ]',
            "ip addr del ${lanDeviceIp}/32 dev lo",
        )

        # Traffic from outside WireGuard and the LAN is refused with 403.
        machine.succeed(
            "ip addr add ${externalIp}/32 dev lo",
            '[ "$(${curl} -sk -o /dev/null -w %{http_code} --interface ${externalIp} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 403 ]',
            "ip addr del ${externalIp}/32 dev lo",
        )
  '';
}
