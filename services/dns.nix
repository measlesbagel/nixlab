# Local DNS resolver on seladonia: serves WireGuard peers and every routed LAN
# zone, with a split-horizon view hiding internal .lab, .kvm, and private
# reverse-proxy records from untrusted zones (IoT, Guest, DMZ).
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
  # Every Caddy vhost except *.kvm.<domain> (which services/kvm.nix registers).
  caddyVhosts = lib.filterAttrs (
    name: _: !(lib.hasSuffix ".${kvm.domain}" name)
  ) config.services.caddy.virtualHosts;
  privateVhosts = lib.attrNames (lib.filterAttrs (_: vhost: !vhost.public) caddyVhosts);
  reservationData = lib.concatLists (
    map (
      zone: lib.mapAttrsToList (name: res: ''"${name}.${lan.domain}. A ${res.ip}"'') zone.reservations
    ) allZones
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
          ++ reservationData
          ++ map (host: ''"${host}. A ${nodes.seladonia.ip}"'') (lib.attrNames caddyVhosts);
      };
      view = [
        {
          name = "untrusted";
          view-first = true;
          local-zone = [
            ''"${lan.domain}." always_nxdomain''
            ''"${kvm.domain}." always_nxdomain''
          ]
          ++ map (host: ''"${host}." always_nxdomain'') privateVhosts;
        }
      ];
    };
  };

  homelab.watchdog.healthChecks = [ "systemctl is-active --quiet unbound.service" ];
}
