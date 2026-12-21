# Edge router services on seladonia: Kea DHCPv4 with declarative reservations,
# IPv4/IPv6 forwarding, WAN NAT, TCP MSS clamping across MTU 9000/1500
# boundaries, and zone-based nftables firewall policies.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.homelab)
    domain
    lan
    networks
    nodes
    wireguard
    ;

  allZones = lib.attrValues networks;
  trustedZones = lib.filter (z: z.trusted) allZones;
  untrustedZones = lib.filter (z: !z.trusted) allZones;
  internetZones = lib.filter (z: z.internet) allZones;
  apAllowedSources = [
    wireguard.subnet
    networks.home.subnet
    networks.lab.subnet
  ];
  apHost = "ap.${domain}";

  ifaceSet = ifaces: lib.concatMapStringsSep ", " (i: ''"${i}"'') ifaces;

  reservationsFor =
    zoneName: zone:
    let
      nodeRes = lib.filter (r: r != null) (
        lib.mapAttrsToList (
          name: node:
          if node.network == zoneName && node.mac != null && node.ip != zone.gateway then
            {
              hw-address = node.mac;
              ip-address = node.ip;
              hostname = name;
            }
          else
            null
        ) nodes
      );
      kvmRes =
        if zoneName == "lab" then
          lib.filter (r: r != null) (
            lib.mapAttrsToList (
              name: node:
              if node.kvm != null && node.kvm.mac != null then
                {
                  hw-address = node.kvm.mac;
                  ip-address = node.kvm.ip;
                  hostname = "${name}-kvm";
                }
              else
                null
            ) nodes
          )
        else
          [ ];
      extraRes = lib.filter (r: r != null) (
        lib.mapAttrsToList (
          name: res:
          if res.mac != null then
            {
              hw-address = res.mac;
              ip-address = res.ip;
              hostname = name;
            }
          else
            null
        ) zone.reservations
      );
    in
    nodeRes ++ kvmRes ++ extraRes;
in
{
  imports = [ ./router.test.nix ];

  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
    "net.ipv4.conf.all.rp_filter" = 2;
    "net.ipv4.conf.default.rp_filter" = 2;
  };

  services.kea.dhcp4 = {
    enable = true;
    settings = {
      interfaces-config.interfaces = map (z: z.interface) allZones;
      lease-database = {
        type = "memfile";
        persist = true;
        name = "/var/lib/kea/dhcp4.leases";
      };
      valid-lifetime = 86400;
      renew-timer = 43200;
      rebind-timer = 75600;
      subnet4 = lib.mapAttrsToList (zoneName: zone: {
        id = zone.vlan;
        inherit (zone) subnet interface;
        pools = [ { pool = "${zone.poolStart} - ${zone.poolEnd}"; } ];
        option-data = [
          {
            name = "routers";
            data = zone.gateway;
          }
          {
            name = "domain-name-servers";
            data = zone.gateway;
          }
        ]
        ++ lib.optional zone.trusted {
          name = "domain-name";
          data = lan.domain;
        };
        reservations = reservationsFor zoneName zone;
      }) networks;
    };
  };

  systemd.services.kea-dhcp4-server = {
    after = [ "systemd-networkd.service" ];
    wants = [ "systemd-networkd.service" ];
    path = [ pkgs.iproute2 ];
    # Wait for systemd-networkd to finish configuring every bridge/VLAN SVI so
    # Kea never races link-up and skips raw DHCP sockets at boot.
    preStart = ''
      for _ in $(seq 1 60); do
        ready=1
        ${lib.concatMapStringsSep "\n" (z: ''
          ip link show dev ${z.interface} 2>/dev/null | grep -q LOWER_UP \
            && ip -4 addr show dev ${z.interface} 2>/dev/null | grep -q "inet ${z.gateway}/24" \
            || ready=0
        '') allZones}
        [ "$ready" -eq 1 ] && break
        sleep 0.5
      done
    '';
  };

  networking.firewall = {
    filterForward = true;

    # DHCPv6-PD client responses on WAN, plus DHCPv4 and DNS on all internal zones.
    interfaces = {
      wan0.allowedUDPPorts = [ 546 ];
    }
    // lib.listToAttrs (
      map (
        z:
        lib.nameValuePair z.interface {
          allowedUDPPorts = [
            53
            67
          ];
          allowedTCPPorts = [ 53 ];
        }
      ) allZones
    );

    extraForwardRules = ''
      # Outbound WAN access for internet-enabled zones (excludes iotLocal).
      iifname { ${ifaceSet (map (z: z.interface) internetZones ++ [ "wg0" ])} } oifname "wan0" accept

      # Homelab may initiate into Home, IoT, Mgmt, and DMZ.
      iifname "${networks.lab.interface}" oifname { ${
        ifaceSet [
          networks.home.interface
          networks.iot.interface
          networks.iotLocal.interface
          networks.mgmt.interface
          networks.dmz.interface
        ]
      } } accept

      # Home may initiate into IoT (cloud and local-only) and Infra Mgmt (Cudy AP UI),
      # but not directly into the Homelab L2/L3 network (Caddy on seladonia proxies HTTPS).
      iifname "${networks.home.interface}" oifname { ${
        ifaceSet [
          networks.iot.interface
          networks.iotLocal.interface
          networks.mgmt.interface
        ]
      } } accept
    '';
  };

  # Guard router INPUT on untrusted zones (IoT, Guest, DMZ) ahead of nixos-fw's
  # global allowedTCPPorts (80/443) so they only reach DHCP, DNS, and ICMP.
  networking.nftables.tables.router-input = {
    family = "inet";
    content = ''
      chain input {
        type filter hook input priority filter - 5; policy accept;
        iifname { ${ifaceSet (map (z: z.interface) untrustedZones)} } jump untrusted_input
      }

      chain untrusted_input {
        ct state established,related accept
        udp dport { 53, 67 } accept
        tcp dport 53 accept
        ip protocol icmp icmp type echo-request accept
        ip6 nexthdr icmpv6 icmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert, echo-request } accept
        drop
      }
    '';
  };

  networking.nftables.tables.router-nat = {
    family = "ip";
    content = ''
      chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname "wan0" masquerade
      }
    '';
  };

  # Clamp TCP MSS to path MTU across MTU 9000 (br-lab) <-> MTU 1500 (WAN/Home/AP).
  networking.nftables.tables.router-mangle = {
    family = "inet";
    content = ''
      chain forward {
        type filter hook forward priority mangle; policy accept;
        tcp flags syn tcp option maxseg size set rt mtu
      }
    '';
  };

  # Private HTTPS reverse proxy for the Cudy AP11000 admin UI (never published to DDNS).
  services.caddy.virtualHosts.${apHost} = {
    public = false;
    extraConfig = ''
      @allowed remote_ip ${lib.concatStringsSep " " apAllowedSources}
      handle @allowed {
        reverse_proxy http://${networks.mgmt.reservations.ap.ip}
      }
      respond 403
    '';
  };

  homelab.watchdog.healthChecks = [ "systemctl is-active --quiet kea-dhcp4-server.service" ];

  assertions = [
    {
      assertion = lib.all (z: z.subnet != wireguard.subnet) (trustedZones ++ untrustedZones);
      message = "Router zone subnets must not overlap the WireGuard subnet.";
    }
    {
      assertion = !(lib.elem apHost config.services.cloudflare-dyndns.domains);
      message = "AP admin vhost must never be published to public Cloudflare DDNS.";
    }
  ];
}
