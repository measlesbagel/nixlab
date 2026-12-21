# Boot-test check of dns.nix (modules/vm-test.nix): verifies trusted zones
# (WireGuard, Home, Lab) resolve internal .lab and public vhost names directly,
# untrusted zones (Guest, IoT) get NXDOMAIN for internal names, and external IPs
# are refused.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.homelab)
    domain
    lan
    kvm
    wireguard
    networks
    nodes
    ;

  dig = lib.getExe' pkgs.dnsutils "dig";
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
  homeClientIp = "10.10.0.200";
  guestClientIp = "10.40.0.200";
  iotClientIp = "10.30.0.200";
  externalIp = "203.0.113.10"; # RFC 5737 TEST-NET-3

  lookups = lib.concatLines (
    lib.mapAttrsToList
      (name: ip: ''[ "$(ip netns exec peer ${dig} +short @${wireguard.address} ${name})" = ${ip} ]'')
      (
        lib.mapAttrs' (name: node: lib.nameValuePair "${name}.${lan.domain}" node.ip) nodes
        // {
          "id.${domain}" = nodes.seladonia.ip;
        }
      )
  );
in
{
  homelab.vmTest.checks.dns = ''
    with subtest("unbound serves internal names to WireGuard, Home, and Lab, hides them from Guest/IoT, and refuses WAN"):
        machine.succeed("[ -e /var/run/netns/peer ] || ${lib.getExe testPeer} ${peerIp}")
        machine.wait_until_succeeds(${builtins.toJSON lookups}, timeout=timedelta(minutes=1))

        # Home clients resolve internal .lab, reserved device, and private vhost names.
        machine.succeed(
            "ip addr add ${homeClientIp}/32 dev lo",
            '[ "$(${dig} +short -b ${homeClientIp} @${networks.home.gateway} seladonia.${lan.domain})" = "${nodes.seladonia.ip}" ]',
            '[ "$(${dig} +short -b ${homeClientIp} @${networks.home.gateway} ap.${lan.domain})" = "${networks.mgmt.reservations.ap.ip}" ]',
            '[ "$(${dig} +short -b ${homeClientIp} @${networks.home.gateway} ap.${domain})" = "${nodes.seladonia.ip}" ]',
            "ip addr del ${homeClientIp}/32 dev lo",
        )

        # Guest and IoT get NXDOMAIN for internal .lab, .kvm, and private vhost records.
        for ip, gw in [("${guestClientIp}", "${networks.guest.gateway}"), ("${iotClientIp}", "${networks.iot.gateway}")]:
            machine.succeed(
                f"ip addr add {ip}/32 dev lo",
                f"${dig} -b {ip} @{gw} seladonia.${lan.domain} | grep -q 'status: NXDOMAIN'",
                f"${dig} -b {ip} @{gw} ap.${lan.domain} | grep -q 'status: NXDOMAIN'",
                f"${dig} -b {ip} @{gw} ap.${domain} | grep -q 'status: NXDOMAIN'",
                f"${dig} -b {ip} @{gw} elegans.${kvm.domain} | grep -q 'status: NXDOMAIN'",
                f"ip addr del {ip}/32 dev lo",
            )

        # Unrecognized external source IPs are refused.
        machine.succeed(
            "ip addr add ${externalIp}/32 dev lo",
            "${dig} -b ${externalIp} @${wireguard.address} seladonia.${lan.domain} | grep -q 'status: REFUSED'",
            "ip addr del ${externalIp}/32 dev lo",
        )

    with subtest("deploy-health fails while unbound is down"):
        machine.succeed("systemctl stop unbound.service")
        machine.fail("deploy-health")
        machine.succeed("systemctl start unbound.service", "deploy-health")
  '';
}
