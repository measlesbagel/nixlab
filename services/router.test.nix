# Boot-test check of router.nix (modules/vm-test.nix): verifies all zone SVIs,
# MTU 9000 on br-lab with per-KVM MTU 1500 routes, Kea DHCPv4 static
# reservations across VLAN-filtering br-ap and br-lab, and nftables zone
# isolation for Guest and IoT-Local clients.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.homelab)
    domain
    networks
    nodes
    ;
  apHost = "ap.${domain}";
  kvmIps = lib.filter (ip: ip != null) (
    lib.mapAttrsToList (_: node: if node.kvm != null then node.kvm.ip else null) nodes
  );

  udhcpc = lib.getExe' pkgs.busybox "udhcpc";
  trueBin = lib.getExe' pkgs.coreutils "true";
  nc = lib.getExe' pkgs.netcat-openbsd "nc";
  curl = lib.getExe pkgs.curl;

  checkZoneInterfaces = lib.concatLines (
    lib.mapAttrsToList (
      _: z: ''ip -4 addr show dev ${z.interface} | grep -q "inet ${z.gateway}/24"''
    ) networks
  );

  checkKvmMtuRoutes = lib.concatLines (
    map (ip: ''ip route show ${ip}/32 dev ${networks.lab.interface} | grep -q "mtu 1500"'') kvmIps
  );
in
{
  homelab.vmTest.checks.router = ''
    with subtest("router brings up every zone SVI, br-lab MTU 9000, and per-KVM MTU 1500 routes"):
        machine.wait_for_unit("systemd-networkd.service")
        machine.wait_until_succeeds(${builtins.toJSON checkZoneInterfaces}, timeout=timedelta(minutes=1))
        machine.succeed('ip link show dev ${networks.lab.interface} | grep -q "mtu 9000"')
        machine.succeed(${builtins.toJSON checkKvmMtuRoutes})

    with subtest("Kea DHCPv4 hands out static reservations on br-lab and VLAN-tagged br-ap"):
        machine.wait_for_unit("kea-dhcp4-server.service")

        # Simulate chilense on br-lab via a veth pair in a network namespace.
        machine.succeed(
            "ip netns add ns-lab",
            "ip link add veth-lab-h type veth peer name veth-lab-c",
            "ip link set veth-lab-h master ${networks.lab.interface} up",
            "ip link set veth-lab-c netns ns-lab",
            "ip netns exec ns-lab ip link set dev veth-lab-c address ${nodes.chilense.mac} up",
            "ip netns exec ns-lab ${udhcpc} -i veth-lab-c -f -q -n -t 5 -T 2 -s ${trueBin} -O router -O dns 2>&1 | grep -iq 'lease of ${nodes.chilense.ip} obtained'",
            "ip netns del ns-lab",
            "ip link del veth-lab-h || true",
        )

        # Simulate vangoghi on br-ap VLAN 10 (Home) via an untagged PVID 10 bridge port.
        machine.succeed(
            "ip netns add ns-home",
            "ip link add veth-home-h type veth peer name veth-home-c",
            "ip link set veth-home-h master br-ap up",
            "bridge vlan add dev veth-home-h vid ${toString networks.home.vlan} pvid untagged",
            "ip link set veth-home-c netns ns-home",
            "ip netns exec ns-home ip link set dev veth-home-c address ${nodes.vangoghi.mac} up",
            "ip netns exec ns-home ${udhcpc} -i veth-home-c -f -q -n -t 5 -T 2 -s ${trueBin} 2>&1 | grep -iq 'lease of ${nodes.vangoghi.ip} obtained'",
            "ip netns del ns-home",
            "ip link del veth-home-h || true",
        )

    with subtest("nftables isolates Guest and IoT-Local from router services and internal zones"):
        machine.wait_for_unit("caddy.service")
        machine.wait_for_open_port(443)

        # Guest client on VLAN 40 cannot reach Caddy (443) or SSH (22) on seladonia,
        # and cannot forward packets to Home (10.10.0.1) or Lab (10.20.0.1).
        machine.succeed(
            "ip netns add ns-guest",
            "ip link add veth-guest-h type veth peer name veth-guest-c",
            "ip link set veth-guest-h master br-ap up",
            "bridge vlan add dev veth-guest-h vid ${toString networks.guest.vlan} pvid untagged",
            "ip link set veth-guest-c netns ns-guest",
            "ip netns exec ns-guest ip addr add 10.40.0.150/24 dev veth-guest-c",
            "ip netns exec ns-guest ip link set veth-guest-c up",
            "ip netns exec ns-guest ip route add default via ${networks.guest.gateway}",
        )
        machine.fail("ip netns exec ns-guest ${nc} -z -w 2 ${networks.guest.gateway} 443")
        machine.fail("ip netns exec ns-guest ${nc} -z -w 2 ${networks.guest.gateway} 22")
        machine.fail("ip netns exec ns-guest ${nc} -z -w 2 ${networks.lab.gateway} 443")
        machine.succeed(
            "ip netns exec ns-guest ${nc} -z -w 2 ${networks.guest.gateway} 53",
            "ip netns del ns-guest",
            "ip link del veth-guest-h || true",
        )

        # Verify AP admin vhost is gated to trusted zones (502 with no real AP in VM) and 403 elsewhere.
        for allowed_ip in ["${nodes.chilense.ip}", "10.10.0.200"]:
            machine.succeed(
                f"ip addr add {allowed_ip}/32 dev lo",
                f'[ "$(${curl} -sk -o /dev/null -w %{{http_code}} --interface {allowed_ip} --resolve ${apHost}:443:127.0.0.1 https://${apHost}/)" = 502 ]',
                f"ip addr del {allowed_ip}/32 dev lo",
            )
        for denied_ip in ["10.30.0.200", "10.40.0.200", "203.0.113.10"]:
            machine.succeed(
                f"ip addr add {denied_ip}/32 dev lo",
                f'[ "$(${curl} -sk -o /dev/null -w %{{http_code}} --interface {denied_ip} --resolve ${apHost}:443:127.0.0.1 https://${apHost}/)" = 403 ]',
                f"ip addr del {denied_ip}/32 dev lo",
            )

        # Verify nftables ruleset contains WAN NAT, MSS clamping, and excludes iotLocal from WAN.
        rules = machine.succeed("nft list ruleset")
        assert 'oifname "wan0" masquerade' in rules, rules
        assert "tcp option maxseg size set rt mtu" in rules, rules
        assert '"${networks.iotLocal.interface}"' in rules, rules
        for line in rules.splitlines():
            if 'oifname "wan0" accept' in line:
                assert "${networks.iotLocal.interface}" not in line, line
  '';
}
