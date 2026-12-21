# Edge router physical port map on seladonia (Minisforum MS-A2):
#   wan0  (Eth #1, igc 2.5GbE,   38:05:25:36:e7:6c) -> Spectrum modem (bridge mode)
#   ap0   (SFP+ #1, i40e 10GbE,  38:05:25:36:e7:6d) -> Cudy AP11000 (untagged mgmt VLAN 50 + tagged SSIDs)
#   lab0  (SFP+ #2, i40e 10GbE,  38:05:25:36:e7:6e) -> 10GbE switch (MTU 9000; PoE switch / ESP-KVMs downstream)
#   home0 (Eth #2, r8169 2.5GbE, 38:05:25:36:e7:6b) -> Living room switch (untagged Home VLAN 10)
{ config, lib, ... }:
let
  inherit (config.homelab) networks nodes;
  apZones = lib.filterAttrs (name: _: name != "lab") networks;
  apVlans = map (z: z.vlan) (lib.attrValues apZones);
  kvmIps = lib.filter (ip: ip != null) (
    lib.mapAttrsToList (_: node: if node.kvm != null then node.kvm.ip else null) nodes
  );

  mkZoneSvi = _name: zone: {
    netdev = lib.nameValuePair "25-${zone.interface}" {
      netdevConfig = {
        Kind = "vlan";
        Name = zone.interface;
        MTUBytes = "1500";
      };
      vlanConfig.Id = zone.vlan;
    };
    network = lib.nameValuePair "30-${zone.interface}" {
      matchConfig.Name = zone.interface;
      address = [ "${zone.gateway}/24" ];
      networkConfig = {
        ConfigureWithoutCarrier = true;
        IPv6SendRA = zone.ipv6SubnetId != null;
        DHCPPrefixDelegation = zone.ipv6SubnetId != null;
      };
      dhcpPrefixDelegationConfig = lib.mkIf (zone.ipv6SubnetId != null) {
        UplinkInterface = "wan0";
        SubnetId = zone.ipv6SubnetId;
        Announce = true;
      };
      ipv6SendRAConfig = lib.mkIf (zone.ipv6SubnetId != null) {
        # Clients use Unbound over static IPv4 gateways so split-horizon views
        # stay enforced without matching dynamic ISP IPv6 prefixes.
        EmitDNS = false;
      };
    };
  };

  svis = lib.mapAttrsToList mkZoneSvi apZones;
in
{
  networking.useDHCP = false;
  # Keep networking.useNetworkd off so services/wireguard.nix keeps its
  # wireguard-wg0.service keygen and health check; systemd-networkd owns all
  # physical, bridge, and VLAN router interfaces directly.
  systemd.network.wait-online.enable = false;

  systemd.network = {
    enable = true;

    # Pin all four NICs by permanent MAC so link names never shift across kernels.
    links = {
      "10-wan0" = {
        matchConfig.PermanentMACAddress = "38:05:25:36:e7:6c";
        linkConfig = {
          Name = "wan0";
          MTUBytes = "1500";
        };
      };
      "10-ap0" = {
        matchConfig.PermanentMACAddress = "38:05:25:36:e7:6d";
        linkConfig = {
          Name = "ap0";
          MTUBytes = "1500";
        };
      };
      "10-lab0" = {
        matchConfig.PermanentMACAddress = "38:05:25:36:e7:6e";
        linkConfig = {
          Name = "lab0";
          MTUBytes = "9000";
        };
      };
      "10-home0" = {
        matchConfig.PermanentMACAddress = "38:05:25:36:e7:6b";
        linkConfig = {
          Name = "home0";
          MTUBytes = "1500";
        };
      };
    };

    netdevs = {
      "20-br-lab" = {
        netdevConfig = {
          Kind = "bridge";
          Name = "br-lab";
          MTUBytes = "9000";
        };
      };
      "20-br-ap" = {
        netdevConfig = {
          Kind = "bridge";
          Name = "br-ap";
          MTUBytes = "1500";
        };
        bridgeConfig = {
          VLANFiltering = true;
          DefaultPVID = "none";
        };
      };
      # Anchor bridge carrier so Kea opens raw DHCP sockets on every zone at
      # boot even while physical switches or the AP are unplugged/rebooting.
      "21-dummy-lab" = {
        netdevConfig = {
          Kind = "dummy";
          Name = "dummy-lab";
          MTUBytes = "9000";
        };
      };
      "21-dummy-ap" = {
        netdevConfig = {
          Kind = "dummy";
          Name = "dummy-ap";
          MTUBytes = "1500";
        };
      };
    }
    // lib.listToAttrs (map (s: s.netdev) svis);

    networks = {
      "10-wan0" = {
        matchConfig.Name = "wan0";
        networkConfig = {
          DHCP = "yes";
          IPv6AcceptRA = true;
          LinkLocalAddressing = "ipv6";
          # Unbound handles recursion directly; ignore ISP DNS servers.
          DNSDefaultRoute = false;
        };
        dhcpV4Config = {
          UseDNS = false;
          UseDomains = false;
          UseRoutes = true;
        };
        dhcpV6Config = {
          UseDNS = false;
          PrefixDelegationHint = "::/60";
          WithoutRA = "solicit";
        };
        ipv6AcceptRAConfig = {
          UseDNS = false;
          DHCPv6Client = "always";
        };
      };

      "20-lab0" = {
        matchConfig.Name = "lab0";
        networkConfig = {
          Bridge = "br-lab";
          LinkLocalAddressing = "no";
          ConfigureWithoutCarrier = true;
        };
      };

      "21-dummy-lab" = {
        matchConfig.Name = "dummy-lab";
        networkConfig = {
          Bridge = "br-lab";
          LinkLocalAddressing = "no";
        };
      };

      "21-dummy-ap" = {
        matchConfig.Name = "dummy-ap";
        networkConfig = {
          Bridge = "br-ap";
          LinkLocalAddressing = "no";
        };
      };

      "20-br-lab" = {
        matchConfig.Name = "br-lab";
        address = [ "${networks.lab.gateway}/24" ];
        networkConfig = {
          ConfigureWithoutCarrier = true;
          IPv6SendRA = true;
          DHCPPrefixDelegation = true;
        };
        dhcpPrefixDelegationConfig = {
          UplinkInterface = "wan0";
          SubnetId = networks.lab.ipv6SubnetId;
          Announce = true;
        };
        ipv6SendRAConfig = {
          EmitDNS = false;
        };
        # Keep jumbo frames between 10GbE hosts while clamping MTU 1500 to non-10GbE ESP-KVMs.
        routes = map (ip: {
          Destination = "${ip}/32";
          Scope = "link";
          MTUBytes = 1500;
        }) kvmIps;
      };

      "20-home0" = {
        matchConfig.Name = "home0";
        networkConfig = {
          Bridge = "br-ap";
          LinkLocalAddressing = "no";
          ConfigureWithoutCarrier = true;
        };
        bridgeVLANs = [
          {
            PVID = networks.home.vlan;
            EgressUntagged = networks.home.vlan;
          }
        ];
      };

      "20-ap0" = {
        matchConfig.Name = "ap0";
        networkConfig = {
          Bridge = "br-ap";
          LinkLocalAddressing = "no";
          ConfigureWithoutCarrier = true;
        };
        bridgeVLANs = [
          {
            PVID = networks.mgmt.vlan;
            EgressUntagged = networks.mgmt.vlan;
          }
        ]
        ++ map (vlan: { VLAN = vlan; }) (lib.filter (v: v != networks.mgmt.vlan) apVlans);
      };

      "20-br-ap" = {
        matchConfig.Name = "br-ap";
        vlan = map (z: z.interface) (lib.attrValues apZones);
        networkConfig = {
          LinkLocalAddressing = "no";
          ConfigureWithoutCarrier = true;
        };
        # Forward every AP/Home VLAN to the bridge's host CPU port for SVI termination.
        bridgeVLANs = map (vlan: { VLAN = vlan; }) apVlans;
      };
    }
    // lib.listToAttrs (map (s: s.network) svis);
  };
}
