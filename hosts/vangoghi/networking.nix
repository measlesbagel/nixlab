{ ... }:
{
  # Wi-Fi laptop; Noctalia's network panel manages profiles via NetworkManager.
  networking.networkmanager.enable = true;
  networking.useDHCP = false;

  # Do not stall boot waiting for Wi-Fi when away from known networks (or in QEMU).
  systemd.services.NetworkManager-wait-online.enable = false;

  users.users.measles.extraGroups = [ "networkmanager" ];
}
