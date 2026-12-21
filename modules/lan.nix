{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.homelab)
    lan
    wireguard
    networks
    nodes
    ;
  hostName = config.networking.hostName;
  selfNode = nodes.${hostName};
  routesViaEndpoint = hostName != wireguard.endpoint;
  hostGateway = networks.${selfNode.network}.gateway;
  # Non-10GbE devices sharing the lab L2 domain (ESP-KVMs on the PoE switch)
  # cannot accept jumbo frames from 10GbE hosts.
  labMtu1500Ips = lib.filter (ip: ip != null) (
    lib.mapAttrsToList (_: node: if node.kvm != null then node.kvm.ip else null) nodes
  );
  needsLabMtu1500 = routesViaEndpoint && selfNode.network == "lab" && labMtu1500Ips != [ ];
in
{
  options.homelab.lan.uplinkDrivers = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Kernel drivers of the host's 10GbE uplinks.";
  };

  config = {
    # Jumbo frames on each host's 10GbE uplink. Only the first matching .link
    # file applies, and this one shadows 99-default.link, so it repeats its
    # policies.
    systemd.network.links = lib.listToAttrs (
      map (
        driver:
        lib.nameValuePair "10-uplink-${driver}" {
          matchConfig.Driver = driver;
          linkConfig = {
            MTUBytes = "9000";
            NamePolicy = "keep kernel database onboard slot path";
            AlternativeNamesPolicy = "database onboard slot path mac";
            MACAddressPolicy = "persistent";
          };
        }
      ) config.homelab.lan.uplinkDrivers
    );

    networking.hosts = lib.mapAttrs' (
      name: node:
      lib.nameValuePair node.ip [
        name
        "${name}.${lan.domain}"
      ]
    ) nodes;

    # Replies to WireGuard peers go back through seladonia on this host's zone
    # so the firewall sees each peer's real address.
    systemd.services.wireguard-route = lib.mkIf routesViaEndpoint {
      description = "Route the WireGuard subnet through its endpoint";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      path = [ pkgs.iproute2 ];
      script = "ip route replace ${wireguard.subnet} via ${hostGateway}";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # The uplink may still be waiting for DHCP.
        Restart = "on-failure";
        RestartSec = 10;
      };
    };

    # Pin MTU 1500 host routes to non-10GbE peers (ESP-KVMs) on the MTU 9000 lab LAN.
    systemd.services.lab-mtu1500-routes = lib.mkIf needsLabMtu1500 {
      description = "Set MTU 1500 host routes for non-10GbE lab peers";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      path = [
        pkgs.gawk
        pkgs.iproute2
      ];
      script = ''
        dev=$(ip -o -4 route show ${networks.lab.subnet} | awk '{print $3; exit}')
        [ -n "$dev" ]
        ${lib.concatMapStringsSep "\n" (
          ip: ''ip route replace ${ip}/32 dev "$dev" scope link mtu 1500''
        ) labMtu1500Ips}
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 10;
      };
    };

    homelab.vmTest.unverifiable =
      lib.optionalAttrs routesViaEndpoint {
        "wireguard-route.service" = "needs the LAN gateway";
      }
      // lib.optionalAttrs needsLabMtu1500 {
        "lab-mtu1500-routes.service" = "needs the lab LAN interface";
      };
  };
}
