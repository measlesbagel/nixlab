# Boot-test check of kvm.nix (modules/vm-test.nix): verifies private DNS records
# over WireGuard and Caddy's access policy on KVM vhosts across zones.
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
  homeDeviceIp = "10.10.0.200";
  iotDeviceIp = "10.30.0.200";
  guestDeviceIp = "10.40.0.200";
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

    with subtest("caddy gates KVM vhosts to WireGuard, Home, and Lab"):
        machine.wait_for_unit("caddy.service")
        machine.wait_for_open_port(443)
        machine.succeed("grep -q 'header_up Host {http.request.host}' /etc/caddy/caddy_config")

        # WireGuard, Lab, and Home clients reach reverse_proxy and get 502 (no real KVM in the VM).
        machine.succeed(
            '[ "$(ip netns exec peer ${curl} -sk -o /dev/null -w %{http_code} --resolve ${sampleHost}:443:${wireguard.address} https://${sampleHost}/)" = 502 ]'
        )
        for allowed_ip in ["${chilenseIp}", "${homeDeviceIp}"]:
            machine.succeed(
                f"ip addr add {allowed_ip}/32 dev lo",
                f'[ "$(${curl} -sk -o /dev/null -w %{{http_code}} --interface {allowed_ip} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 502 ]',
                f"ip addr del {allowed_ip}/32 dev lo",
            )

        # IoT, Guest, and external sources are refused with 403.
        for denied_ip in ["${iotDeviceIp}", "${guestDeviceIp}", "${externalIp}"]:
            machine.succeed(
                f"ip addr add {denied_ip}/32 dev lo",
                f'[ "$(${curl} -sk -o /dev/null -w %{{http_code}} --interface {denied_ip} --resolve ${sampleHost}:443:127.0.0.1 https://${sampleHost}/)" = 403 ]',
                f"ip addr del {denied_ip}/32 dev lo",
            )
  '';
}
