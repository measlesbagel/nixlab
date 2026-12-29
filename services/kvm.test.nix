# Boot-test check of kvm.nix (modules/vm-test.nix): verifies private DNS records
# over WireGuard, Caddy's access policy on KVM vhosts, and self-hosted OTA
# manifest/firmware serving across zones.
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
  otaHost = kvm.ota.host;
  chilenseIp = nodes.chilense.ip;
  homeDeviceIp = "10.10.0.200";
  iotDeviceIp = "10.30.0.200";
  guestDeviceIp = "10.40.0.200";
  externalIp = "203.0.113.10"; # RFC 5737 TEST-NET-3

  dig = lib.getExe' pkgs.dnsutils "dig";
  curl = lib.getExe pkgs.curl;
  jq = lib.getExe pkgs.jq;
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
        // {
          ${otaHost} = nodes.seladonia.ip;
        }
        // lib.mapAttrs' (name: node: lib.nameValuePair "${name}-kvm.${lan.domain}" node.kvm.ip) kvmNodes
      )
  );
in
{
  homelab.vmTest.checks.kvm = ''
    with subtest("unbound resolves KVM proxy, OTA, and direct names for WireGuard peers"):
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

    with subtest("caddy serves self-hosted OTA manifest and firmware only to trusted zones"):
        machine.succeed(
            'ip netns exec peer ${curl} -skf -D /tmp/ota.hdr -o /tmp/ota-manifest.json --resolve ${otaHost}:443:${wireguard.address} https://${otaHost}/p4-eth-rev3/manifest.json',
            'grep -iq "^cache-control:.*no-cache" /tmp/ota.hdr',
            '[ "$(wc -c < /tmp/ota-manifest.json)" -lt 512 ]',
            '[ "$(${jq} -r .board /tmp/ota-manifest.json)" = "p4-eth-rev3" ]',
            '[ "$(${jq} -r .file /tmp/ota-manifest.json)" = "espkvm.bin" ]',
            '${jq} -r .version /tmp/ota-manifest.json | grep -Eq "^v\\.[0-9]+\\.[0-9]+\\.[0-9]+$"',
            'ip netns exec peer ${curl} -skf -o /tmp/ota.bin --resolve ${otaHost}:443:${wireguard.address} https://${otaHost}/p4-eth-rev3/espkvm.bin',
            '[ "$(stat -c %s /tmp/ota.bin)" = "$(${jq} -r .size /tmp/ota-manifest.json)" ]',
            '[ "$(sha256sum /tmp/ota.bin | cut -d" " -f1)" = "$(${jq} -r .sha256 /tmp/ota-manifest.json)" ]',
            'rm -f /tmp/ota.hdr /tmp/ota-manifest.json /tmp/ota.bin',
        )
        for allowed_ip in ["${chilenseIp}", "${homeDeviceIp}"]:
            machine.succeed(
                f"ip addr add {allowed_ip}/32 dev lo",
                f'[ "$(${curl} -sk -o /dev/null -w %{{http_code}} --interface {allowed_ip} --resolve ${otaHost}:443:127.0.0.1 https://${otaHost}/p4-eth-rev3/manifest.json)" = 200 ]',
                f"ip addr del {allowed_ip}/32 dev lo",
            )
        for denied_ip in ["${iotDeviceIp}", "${guestDeviceIp}", "${externalIp}"]:
            machine.succeed(
                f"ip addr add {denied_ip}/32 dev lo",
                f'[ "$(${curl} -sk -o /dev/null -w %{{http_code}} --interface {denied_ip} --resolve ${otaHost}:443:127.0.0.1 https://${otaHost}/p4-eth-rev3/manifest.json)" = 403 ]',
                f"ip addr del {denied_ip}/32 dev lo",
            )
  '';
}
