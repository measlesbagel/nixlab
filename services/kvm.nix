# Out-of-band ESP-KVM fleet: trusted TLS reverse proxy on seladonia and private
# DNS for WireGuard peers, restricted to admin sources (WireGuard + chilense).
# Direct LAN IPs remain reachable as break-glass (<name>-kvm) if seladonia is down.
{ config, lib, ... }:
let
  inherit (config.homelab)
    domain
    lan
    kvm
    wireguard
    nodes
    addressesOf
    ;

  kvmNodes = lib.filterAttrs (_: node: node.kvm != null) nodes;
  allowedSources = lib.unique (
    lib.concatMap addressesOf [
      wireguard.subnet
      "homoeomma"
    ]
  );
in
{
  imports = [ ./kvm.test.nix ];

  security.acme.certs.${domain}.extraDomainNames = [ "*.${kvm.domain}" ];

  services.caddy.virtualHosts = lib.mapAttrs' (
    name: node:
    lib.nameValuePair "${name}.${kvm.domain}" {
      public = false;
      # Preserve the incoming Host header: ESP-KVM's CSRF check compares Origin
      # directly against Host. Cap idle backend sockets for the ESP32-P4.
      extraConfig = ''
        @allowed remote_ip ${lib.concatStringsSep " " allowedSources}
        handle @allowed {
          reverse_proxy https://${node.kvm.ip} {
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
