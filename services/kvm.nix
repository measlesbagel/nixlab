# Out-of-band ESP-KVM fleet: trusted TLS reverse proxy and self-hosted pull-OTA
# release server on seladonia, plus private DNS for WireGuard and trusted LAN
# zones. Direct lab IPs remain reachable as break-glass (<name>-kvm) if
# seladonia is down.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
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
  otaHost = "fw.${kvm.domain}";
  otaRelease = inputs.espkvm-blood.packages.${pkgs.stdenv.hostPlatform.system}.espkvm-ota-release;
in
{
  imports = [
    ./kvm.test.nix
    inputs.espkvm-blood.nixosModules.espkvm-ota-server
  ];

  options.homelab.kvm.ota = {
    host = mkOption {
      type = types.str;
      readOnly = true;
      default = otaHost;
      description = "Private HTTPS host serving ESP-KVM OTA manifests and firmware images.";
    };
    releasePackage = mkOption {
      type = types.package;
      readOnly = true;
      default = otaRelease;
      description = "Nix-built espkvm-ota-release derivation served by seladonia.";
    };
    inventory = mkOption {
      type = types.attrsOf types.anything;
      readOnly = true;
      default = {
        devices = lib.mapAttrsToList (
          name: node:
          {
            inherit name;
            inherit (node.kvm) board otaOrder;
            proxyUrl = "https://${name}.${kvm.domain}";
            directIp = node.kvm.ip;
            settings = {
              net_hostname = "espkvm-${name}";
              upd_url = "https://${otaHost}/${node.kvm.board}/manifest.json";
            }
            // lib.optionalAttrs (node.mac != null) {
              pwr_wol_mac = node.mac;
            }
            // node.kvm.settings;
          }
          // lib.optionalAttrs (node.kvm.oidc != null) {
            inherit (node.kvm) oidc;
          }
        ) kvmNodes;
      };
      description = "Non-secret fleet inventory consumed by `nix run .#espkvm-fleet`.";
    };
  };

  config = {
    security.acme.certs.${domain}.extraDomainNames = [ "*.${kvm.domain}" ];

    services.espkvm-ota-server = {
      enable = true;
      hostName = otaHost;
      releasePackage = otaRelease;
      inherit allowedSources;
    };

    services.caddy.virtualHosts =
      lib.mapAttrs' (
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
      ) kvmNodes
      // {
        ${otaHost}.public = false;
      };

    services.unbound.settings.server = {
      local-zone = [ ''"${kvm.domain}." static'' ];
      local-data =
        lib.mapAttrsToList (name: _: ''"${name}.${kvm.domain}. A ${nodes.seladonia.ip}"'') kvmNodes
        ++ [ ''"${otaHost}. A ${nodes.seladonia.ip}"'' ]
        ++ lib.mapAttrsToList (name: node: ''"${name}-kvm.${lan.domain}. A ${node.kvm.ip}"'') kvmNodes;
    };

    assertions = [
      {
        assertion =
          !lib.any (d: lib.hasSuffix ".${kvm.domain}" d) config.services.cloudflare-dyndns.domains;
        message = "KVM vhosts must never be published to public Cloudflare DDNS.";
      }
    ];
  };
}
