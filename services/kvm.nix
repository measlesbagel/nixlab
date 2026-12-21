# Out-of-band ESP-KVM fleet: trusted TLS reverse proxy on seladonia and private
# DNS for WireGuard and trusted LAN zones. Direct lab IPs remain reachable as
# break-glass (<name>-kvm) if seladonia is down.
{ config, lib, ... }:
let
  inherit (config.homelab)
    domain
    lan
    kvm
    wireguard
    networks
    nodes
    ;

  kvmNodes = lib.filterAttrs (_: node: node.kvm != null) nodes;
  allowedSources = [
    wireguard.subnet
    networks.home.subnet
    networks.lab.subnet
  ];
in
{
  imports = [ ./kvm.test.nix ];

  security.acme.certs.${domain}.extraDomainNames = [ "*.${kvm.domain}" ];

  services.caddy.virtualHosts = lib.mapAttrs' (
    name: node:
    lib.nameValuePair "${name}.${kvm.domain}" {
      public = false;
      # Explicitly preserve incoming Host: Caddy's HTTPS transport otherwise
      # rewrites Host to the upstream IP:443, breaking ESP-KVM's Origin == Host
      # check on WebRTC and WebSockets. Cap idle sockets for the ESP32-P4.
      extraConfig = ''
        @allowed remote_ip ${lib.concatStringsSep " " allowedSources}
        handle @allowed {
          reverse_proxy https://${node.kvm.ip} {
            header_up Host {http.request.host}
            flush_interval -1
            transport http {
              tls_insecure_skip_verify
              keepalive_idle_conns_per_host 2
            }
          }
        }
        respond 403
      '';
    }
  ) kvmNodes;

  services.unbound.settings.server = {
    local-zone = [ ''"${kvm.domain}." static'' ];
    local-data =
      lib.mapAttrsToList (name: _: ''"${name}.${kvm.domain}. A ${nodes.seladonia.ip}"'') kvmNodes
      ++ lib.mapAttrsToList (name: node: ''"${name}-kvm.${lan.domain}. A ${node.kvm.ip}"'') kvmNodes;
  };

  assertions = [
    {
      assertion =
        !lib.any (d: lib.hasSuffix ".${kvm.domain}" d) config.services.cloudflare-dyndns.domains;
      message = "KVM vhosts must never be published to public Cloudflare DDNS.";
    }
  ];
}
