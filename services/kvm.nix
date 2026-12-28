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
    oidc = mkOption {
      type = types.submodule {
        options = {
          enable = mkOption {
            type = types.bool;
            default = true;
            description = "Offer browser OIDC sign-in on every blade.";
          };
          mcp = mkOption {
            type = types.bool;
            default = true;
            description = "Enable OAuth 2.1 Resource Server (RFC 9728 / RFC 9068) on /mcp.";
          };
          label = mkOption {
            type = types.str;
            default = "Pocket ID";
            description = "Provider label shown on the ESP-KVM sign-in button.";
          };
          issuer = mkOption {
            type = types.str;
            default = "https://id.${domain}";
            description = "OIDC issuer URL.";
          };
          ownerGroup = mkOption {
            type = types.str;
            default = "nixlab-admins";
            description = "Pocket ID group mapped to ESP-KVM owner access.";
          };
          viewerGroup = mkOption {
            type = types.str;
            default = "";
            description = "Optional Pocket ID group mapped to ESP-KVM view-only access.";
          };
          allowCimd = mkOption {
            type = types.bool;
            default = true;
            description = "Allow CIMD MCP clients on every blade's Pocket ID API resource.";
          };
          mcpScopes = mkOption {
            type = types.listOf (
              types.enum [
                "kvm:read"
                "kvm:input"
                "kvm:power"
              ]
            );
            default = [
              "kvm:read"
              "kvm:input"
              "kvm:power"
            ];
            description = "OAuth scopes granted to CIMD and mcpClients on each blade's /mcp API.";
          };
          mcpClients = mkOption {
            type = types.listOf types.str;
            # Public PKCE client ID for T3 Code (non-secret); matched by ID or name.
            default = [ "3b0d5808-b808-4713-9145-3226b82c0ab7" ];
            description = "Additional Pocket ID OIDC client IDs or names granted user-delegated access to every blade's /mcp API.";
          };
        };
      };
      default = { };
      description = "Declarative Pocket ID OIDC and MCP OAuth configuration reconciled by kvm-sync.";
    };
    fleet = mkOption {
      type = types.attrsOf types.anything;
      readOnly = true;
      default = lib.mapAttrs (name: node: {
        url = "https://${name}.${kvm.domain}";
        mcpUrl = "https://${name}.${kvm.domain}/mcp";
        callbackUrl = "https://${name}.${kvm.domain}/api/v1/auth/oidc/callback";
        defaultClientId = "espkvm-${name}";
        settings =
          kvm.settings
          // {
            net_hostname = "espkvm-${name}";
          }
          // lib.optionalAttrs (node.mac != null) {
            pwr_wol_mac = node.mac;
          };
      }) kvmNodes;
      description = "Per-host KVM URLs and resolved declarative settings consumed by kvm-sync.";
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
