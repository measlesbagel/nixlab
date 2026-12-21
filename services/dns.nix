# Local DNS resolver on seladonia: serves WireGuard peers and every routed LAN
# zone, with a split-horizon view hiding internal .lab and .kvm records from
# untrusted zones (IoT, Guest, DMZ).
{ config, lib, ... }:
let
  inherit (config.homelab)
    lan
    kvm
    wireguard
    networks
    nodes
    ;

  allZones = lib.attrValues networks;
  untrustedZones = lib.filter (z: !z.trusted) allZones;
  publicVhosts = lib.attrNames (
    lib.filterAttrs (_: vhost: vhost.public) config.services.caddy.virtualHosts
  );
in
{
  imports = [ ./dns.test.nix ];

  services.unbound = {
    enable = true;
    # seladonia is the edge router and resolves locally through Unbound.
    resolveLocalQueries = true;
    settings = {
      server = {
        interface = [
          "127.0.0.1"
          "::1"
          wireguard.address
        ]
        ++ map (z: z.gateway) allZones;
        # wg0 and zone SVIs may come up after unbound.
        ip-freebind = true;
        access-control = [
          "127.0.0.0/8 allow"
          "::1/128 allow"
          "${wireguard.subnet} allow"
        ]
        ++ map (z: "${z.subnet} allow") allZones;
        access-control-view = map (z: ''"${z.subnet}" untrusted'') untrustedZones;
        local-zone = [ ''"${lan.domain}." static'' ];
        local-data =
          lib.mapAttrsToList (name: node: ''"${name}.${lan.domain}. A ${node.ip}"'') nodes
          ++ map (host: ''"${host}. A ${nodes.seladonia.ip}"'') publicVhosts;
      };
      view = [
        {
          name = "untrusted";
          view-first = true;
          local-zone = [
            ''"${lan.domain}." always_nxdomain''
            ''"${kvm.domain}." always_nxdomain''
          ];
        }
      ];
    };
  };

  homelab.watchdog.healthChecks = [ "systemctl is-active --quiet unbound.service" ];
}
