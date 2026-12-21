# DNS-only records (not proxied), matching the router's port forwards.
{ config, lib, ... }:
{
  services.cloudflare-dyndns = {
    enable = true;
    apiTokenFile = "/var/lib/opnix/secrets/cloudflareDnsToken";
    domains = lib.attrNames (
      lib.filterAttrs (_: vhost: vhost.public) config.services.caddy.virtualHosts
    );
  };

  # Shared with caddy.nix: Zone:Zone:Read and Zone:DNS:Edit on this one zone.
  services.onepassword-secrets.secrets.cloudflareDnsToken = {
    reference = "op://homelab/cloudflare-dns-token/token";
    services = [ "cloudflare-dyndns" ];
  };

  # Triggered every 5m by cloudflare-dyndns.timer; keep off multi-user.target
  # so switches do not race Unbound restarts.
  systemd.services.cloudflare-dyndns = {
    after = [
      "network-online.target"
      "unbound.service"
    ];
    wantedBy = lib.mkForce [ ];
  };
}
