{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  inherit (config.homelab) nodes networks;
in
{
  options.homelab = {
    addressesOf = mkOption {
      type = types.functionTo (types.listOf types.str);
      readOnly = true;
      default =
        source:
        if nodes ? ${source} then
          [ nodes.${source}.ip ]
        else
          let
            members = lib.filterAttrs (_: node: node.genus == source) nodes;
          in
          if members != { } then lib.mapAttrsToList (_: node: node.ip) members else [ source ];
      description = "The addresses a host name, genus or literal address or CIDR stands for.";
    };
    domain = mkOption {
      type = types.str;
      default = "measlesbagel.dev";
    };
    networks = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            vlan = mkOption { type = types.int; };
            interface = mkOption { type = types.str; };
            subnet = mkOption { type = types.str; };
            gateway = mkOption { type = types.str; };
            poolStart = mkOption { type = types.str; };
            poolEnd = mkOption { type = types.str; };
            trusted = mkOption {
              type = types.bool;
              default = false;
              description = "Receives internal .lan/.kvm DNS and can reach router services.";
            };
            internet = mkOption {
              type = types.bool;
              default = true;
              description = "Allowed to forward outbound traffic to WAN.";
            };
            ipv6SubnetId = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "DHCPv6-PD subnet ID on seladonia (null disables IPv6-PD on this zone).";
            };
            reservations = mkOption {
              type = types.attrsOf (
                types.submodule {
                  options = {
                    ip = mkOption { type = types.str; };
                    mac = mkOption {
                      type = types.nullOr types.str;
                      default = null;
                    };
                  };
                }
              );
              default = { };
              description = "Static DHCP reservations beyond homelab.nodes (e.g. APs, switches, media gear).";
            };
          };
        }
      );
      default = { };
      description = "Routed L3 zones owned by seladonia (services/router.nix).";
    };
    lan.subnet = mkOption {
      type = types.str;
      default = networks.lab.subnet;
      description = "Primary homelab subnet (where chilense and lab hosts live).";
    };
    lan.domain = mkOption {
      type = types.str;
      default = "lan.${config.homelab.domain}";
      description = "Hosts answer as <name> and <name>.<this>, on the hosts, LAN, and over WireGuard.";
    };
    kvm.domain = mkOption {
      type = types.str;
      default = "kvm.${config.homelab.domain}";
      description = "Out-of-band IP-KVMs answer as <name>.<this> through seladonia's reverse proxy.";
    };
    breakGlassKey = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        Public half of the break-glass SSH key in 1Password, for when Pocket ID
        or seladonia is down. Accepted for measles and deploy from the LAN only.
      '';
    };
    wireguard = {
      endpoint = mkOption {
        type = types.str;
        default = "seladonia";
        description = "The edge router that terminates WireGuard.";
      };
      subnet = mkOption {
        type = types.str;
        default = "10.100.0.0/24";
      };
      address = mkOption {
        type = types.str;
        default = "10.100.0.1";
        description = "The endpoint's address in the subnet.";
      };
      port = mkOption {
        type = types.port;
        default = 51820;
      };
      publicKey = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "The endpoint's public key, generated on its first boot (`wg show wg0 public-key`).";
      };
      peers = mkOption {
        type = types.attrsOf (
          types.submodule {
            options = {
              ip = mkOption { type = types.str; };
              publicKey = mkOption { type = types.str; };
            };
          }
        );
        default = { };
        description = "Remote-access devices. Each makes its own key; every peer is an admin.";
      };
    };
    nodes = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            network = mkOption {
              type = types.str;
              default = "lab";
              description = "Zone key in homelab.networks where this host lives.";
            };
            ip = mkOption { type = types.str; };
            mac = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Permanent MAC for Kea static DHCP reservation on seladonia.";
            };
            genus = mkOption {
              type = types.str;
              description = "The role, named for the host's tarantula genus (docs/taxonomy.md); also a host group.";
            };
            sshHostKey = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = ''
                The host's `/etc/ssh/ssh_host_ed25519_key.pub` line, once it
                is provisioned. Public by design.
              '';
            };
            bootstrapTarget = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = ''
                SSH target on the machine's pre-NixOS OS, used once by
                `provision --bootstrap`. Reinstalls go through deploy@<host>.
              '';
            };
            roles = mkOption {
              type = types.listOf types.str;
              default = [ ];
            };
            os = mkOption {
              type = types.str;
              default = "nixos";
            };
            kvm = mkOption {
              type = types.nullOr (
                types.submodule {
                  options = {
                    ip = mkOption { type = types.str; };
                    mac = mkOption {
                      type = types.nullOr types.str;
                      default = null;
                    };
                    board = mkOption {
                      type = types.str;
                      default = "p4-eth-rev3";
                      description = "ESP-KVM board profile served under fw.<kvm.domain>/<board>/.";
                    };
                    otaOrder = mkOption {
                      type = types.int;
                      default = 100;
                      description = "Rolling OTA wave order (lower numbers update first).";
                    };
                    settings = mkOption {
                      type = types.attrsOf (
                        types.oneOf [
                          types.bool
                          types.int
                          types.str
                        ]
                      );
                      default = { };
                      description = "Per-blade ESP-KVM settings overrides merged over fleet defaults.";
                    };
                    oidc = mkOption {
                      type = types.nullOr (types.attrsOf types.anything);
                      default = null;
                      description = "Optional non-secret per-blade OIDC payload synced by espkvm-fleet.";
                    };
                  };
                }
              );
              default = null;
              description = "Out-of-band ESP-KVM blade attached to this host (100/1000 Mbps on the lab PoE switch).";
            };
          };
        }
      );
      default = { };
    };
  };

  config.homelab = {
    breakGlassKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMmndbVwzFxA4x1OmneXuIxGUikyyL9Mj/cGu3MPR7IL";
    wireguard = {
      publicKey = "l9ayZibZ1YiaOFxbjWZ27/OH0UAHtVgq3xG8tSEuEyU=";
      peers.phone = {
        ip = "10.100.0.2";
        publicKey = "kG4KRpk88V54ABKiDbXbZllmcfYdkYD7kxuvX5j0rBM=";
      };
    };

    networks = {
      home = {
        vlan = 10;
        interface = "br-ap.10";
        subnet = "10.10.0.0/24";
        gateway = "10.10.0.1";
        poolStart = "10.10.0.100";
        poolEnd = "10.10.0.250";
        trusted = true;
        ipv6SubnetId = "0x1";
        reservations = {
          shield = {
            ip = "10.10.0.20";
            mac = "48:b0:2d:75:86:1c";
          };
          tv = {
            ip = "10.10.0.21";
            mac = "f8:01:b4:be:26:21";
          };
          kef = {
            ip = "10.10.0.22";
            mac = "84:17:15:15:62:8d";
          };
          odin3 = {
            ip = "10.10.0.30";
            mac = "9c:04:b6:07:d3:c3";
          };
        };
      };
      lab = {
        vlan = 20;
        interface = "br-lab";
        subnet = "10.20.0.0/24";
        gateway = "10.20.0.1";
        poolStart = "10.20.0.200";
        poolEnd = "10.20.0.250";
        trusted = true;
        ipv6SubnetId = "0x2";
      };
      iot = {
        vlan = 30;
        interface = "br-ap.30";
        subnet = "10.30.0.0/24";
        gateway = "10.30.0.1";
        poolStart = "10.30.0.100";
        poolEnd = "10.30.0.250";
        ipv6SubnetId = "0x3";
      };
      iotLocal = {
        vlan = 31;
        interface = "br-ap.31";
        subnet = "10.30.1.0/24";
        gateway = "10.30.1.1";
        poolStart = "10.30.1.100";
        poolEnd = "10.30.1.250";
        internet = false;
      };
      guest = {
        vlan = 40;
        interface = "br-ap.40";
        subnet = "10.40.0.0/24";
        gateway = "10.40.0.1";
        poolStart = "10.40.0.100";
        poolEnd = "10.40.0.250";
        ipv6SubnetId = "0x4";
      };
      mgmt = {
        vlan = 50;
        interface = "br-ap.50";
        subnet = "10.50.0.0/24";
        gateway = "10.50.0.1";
        poolStart = "10.50.0.100";
        poolEnd = "10.50.0.200";
        trusted = true;
        reservations.ap = {
          ip = "10.50.0.2";
          mac = "d4:0d:ab:33:ac:72";
        };
      };
      dmz = {
        vlan = 60;
        interface = "br-ap.60";
        subnet = "10.60.0.0/24";
        gateway = "10.60.0.1";
        poolStart = "10.60.0.100";
        poolEnd = "10.60.0.200";
        ipv6SubnetId = "0x6";
      };
    };

    nodes = {
      seladonia = {
        genus = "typhochlaena";
        ip = "10.20.0.1";
        mac = "38:05:25:36:e7:6e";
        sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICZ16UQxw+7/mdsoVsWffR7RvWceKoodwgxNByLtlexP";
        kvm = {
          ip = "10.20.0.101";
          mac = "e8:f6:0a:eb:ad:97";
          otaOrder = 90;
        };
        roles = [
          "edge"
          "router"
          "services"
        ];
      };
      chilense = {
        genus = "homoeomma";
        ip = "10.20.0.10";
        mac = "74:19:f8:1f:2d:71";
        kvm = {
          ip = "10.20.0.110";
          mac = "e8:f6:0a:eb:80:7d";
          otaOrder = 40;
        };
        roles = [ "desktop" ];
      };
      albipes = {
        genus = "hapalotremus";
        ip = "10.20.0.20";
        mac = "6c:1f:f7:3f:ba:59";
        kvm = {
          ip = "10.20.0.120";
          mac = "e8:f6:0a:e8:17:25";
          otaOrder = 10;
        };
        bootstrapTarget = "root@albipes.lan.measlesbagel.dev"; # UGOS, root SSH enabled for provisioning
        roles = [
          "storage"
          "backup"
          "ups-server"
        ];
      };
      vangoghi = {
        network = "home";
        genus = "hapalopus";
        ip = "10.10.0.11";
        mac = "f8:a2:d6:5c:3b:cb";
        sshHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPV+7EaJU4vFSGPnEjRZvv945ixEeYhFmu6RmzIlfTYJ";
        bootstrapTarget = "root@vangoghi.lan.measlesbagel.dev";
        roles = [
          "desktop"
          "console"
        ];
      };

      elegans = {
        genus = "cyriocosmus";
        ip = "10.20.0.50";
        mac = "30:c5:99:bc:e7:99";
        kvm = {
          ip = "10.20.0.150";
          mac = "e8:f6:0a:e7:fd:9a";
          otaOrder = 30;
        };
        # DGX OS; root takes keys only, added via sparkrun's sudo.
        bootstrapTarget = "root@elegans.lan.measlesbagel.dev";
        roles = [
          "gpu"
          "inference"
        ];
      };
      leetzi = {
        genus = "cyriocosmus";
        ip = "10.20.0.51";
        mac = "30:c5:99:bc:ee:e9";
        kvm = {
          ip = "10.20.0.151";
          mac = "80:f1:b2:da:e1:de";
          otaOrder = 20;
        };
        # DGX OS; root takes keys only, added via sparkrun's sudo.
        bootstrapTarget = "root@leetzi.lan.measlesbagel.dev";
        roles = [
          "gpu"
          "inference"
        ];
      };
    };
  };
}
