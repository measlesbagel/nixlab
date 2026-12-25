# Out-of-band ESP-KVM fleet: trusted TLS reverse proxy on seladonia, private
# DNS for WireGuard and trusted LAN zones, and declarative fleet settings
# applied by `nix run .#kvm-sync`. Direct lab IPs remain reachable as
# break-glass (<name>-kvm) if seladonia is down.
{ config, lib, ... }:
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
in
{
  imports = [ ./kvm.test.nix ];

  options.homelab.kvm = {
    settings = mkOption {
      type = types.attrsOf (
        types.oneOf [
          types.bool
          types.int
          types.str
        ]
      );
      default = {
        # Video: H.264 4 Mbps + WebRTC; ESP-KVM encodes on-demand only while viewed.
        vid_codec = 1;
        h264_kbps = 4000;
        vid_fps_max = 60;
        vid_adapt = true;
        h264_guard = true;
        webrtc_enable = true;
        # Agentic /mcp endpoint (v0.98+); auth stays required on every blade.
        agent_api = true;
        sec_auth = true;
        sec_https = true;
        # Safety and timekeeping.
        net_dhcp = true;
        net_ipv6 = true;
        net_watchdog = true;
        sched_ntp = "pool.ntp.org";
        sched_tz = "CST6CDT,M3.2.0,M11.1.0";
        therm_guard = true;
        therm_warn = 70;
        therm_stop = 85;
        upd_check = true;
        fw_fetch = false;
      };
      description = "Baseline ESP-KVM /api/v1/settings applied to every blade by kvm-sync.";
    };
    tokenScopes = mkOption {
      type = types.submodule {
        options = {
          input = mkOption {
            type = types.bool;
            default = true;
          };
          power = mkOption {
            type = types.bool;
            default = true;
          };
        };
      };
      default = { };
      description = "Scopes requested when kvm-sync mints per-blade MCP agent tokens.";
    };
    fleet = mkOption {
      type = types.attrsOf types.anything;
      readOnly = true;
      default = lib.mapAttrs (name: node: {
        url = "https://${name}.${kvm.domain}";
        mcpUrl = "https://${name}.${kvm.domain}/mcp";
        settings =
          kvm.settings
          // {
            net_hostname = "espkvm-${name}";
          }
          // lib.optionalAttrs (node.mac != null) {
            pwr_wol_mac = node.mac;
          };
      }) kvmNodes;
      description = "Per-host KVM URLs and resolved declarative settings consumed by kvm-sync and kvm-mcp.";
    };
  };

  config = {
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
  };
}
