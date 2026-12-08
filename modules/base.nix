{ lib, pkgs, ... }:
{
  nixpkgs.config.allowUnfree = true;

  # nixos-generate-config's not-detected.nix sets this, but these host
  # configs are hand-written; without it no linux-firmware is installed.
  hardware.enableRedistributableFirmware = true;

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = true;
      # albipes has a 128 GB OS disk and the Sparks share / with models and
      # remote kernel builds; trigger GC mid-build before running out of space.
      min-free = 10 * 1024 * 1024 * 1024;
      max-free = 20 * 1024 * 1024 * 1024;
      trusted-users = [ "deploy" ];
    };
    gc = {
      automatic = true;
      dates = "weekly";
      # Matches the two-week snapshot and restic retention.
      options = "--delete-older-than 14d";
    };
  };

  # Catch-up runs from persistent=true can land near the nightly reboot window.
  homelab.reboot.blockers = [ "nix-gc.service" ];

  # Every host has a 1 GiB ESP; comin caps its own profile, this caps manual deploys.
  boot.loader.systemd-boot.configurationLimit = 10;

  time.timeZone = "America/New_York";
  i18n.defaultLocale = "en_US.UTF-8";

  networking.useDHCP = lib.mkDefault true;

  # Who may log in, and from where, is modules/ssh.nix; LAN port 22 stays shut
  # to everything else.
  services.openssh = {
    enable = true;
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # Logins are opkssh or the break-glass key (modules/ssh.nix).
  users.users = {
    measles = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
    };
    deploy = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
    };
  };
  security.sudo.wheelNeedsPassword = false;

  environment.systemPackages = with pkgs; [
    git
    htop
    vim
  ];

  system.stateVersion = "25.11";
}
