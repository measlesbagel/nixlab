# Shared Wayland desktop: Umbriel, Noctalia shell/greeter, and Luciole.
# Keep packages minimal here; host-specific hardware and user tools live elsewhere.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = "measles";
  inherit (config.fonts.fontconfig) defaultFonts;
in
{
  programs.umbriel.enable = true;
  # Umbriel's autostart runs Noctalia; no separate systemd unit.
  programs.noctalia.enable = true;

  services.displayManager.noctalia-greeter.enable = true;
  services.gnome.gnome-keyring.enable = true;

  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };

  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };

  # Umbriel's portal config prefers Luciole for Open/Save dialogs; extraPortals
  # wires its D-Bus FileManager1 and FileChooser portal services.
  xdg.portal.extraPortals = [ pkgs.luciole ];
  xdg.mime.defaultApplications."inode/directory" = "dev.noctalia.luciole.desktop";

  services.upower.enable = true;
  services.power-profiles-daemon.enable = true;
  services.udisks2.enable = true;
  services.gvfs.enable = true;

  environment.systemPackages = with pkgs; [
    adw-gtk3
    adwaita-icon-theme
    ghostty
    luciole
    wl-clipboard
  ];

  fonts = {
    packages = with pkgs; [
      noto-fonts
      noto-fonts-color-emoji
      nerd-fonts.jetbrains-mono
    ];
    fontconfig.defaultFonts = {
      sansSerif = [ "Noto Sans" ];
      serif = [ "Noto Serif" ];
      monospace = [ "JetBrainsMono Nerd Font Mono" ];
      emoji = [ "Noto Color Emoji" ];
    };
  };

  homelab.vmTest.checks.desktop =
    let
      fcMatch = lib.getExe' pkgs.fontconfig "fc-match";
      pactl = lib.getExe' pkgs.pulseaudio "pactl";
      gio = lib.getExe' pkgs.glib "gio";
    in
    ''
      with subtest("greetd shows the Noctalia greeter"):
          machine.wait_for_unit("greetd.service")
          machine.wait_until_succeeds("journalctl -b -t noctalia-greeter -o cat | grep -q 'presented first frame'", timeout=timedelta(minutes=1))

      with subtest("fontconfig resolves the desktop's font families to installed fonts"):
          for pattern, family in {
              "sans-serif": ${builtins.toJSON (lib.head defaultFonts.sansSerif)},
              "serif": ${builtins.toJSON (lib.head defaultFonts.serif)},
              "monospace": ${builtins.toJSON (lib.head defaultFonts.monospace)},
              "emoji": ${builtins.toJSON (lib.head defaultFonts.emoji)},
          }.items():
              matched = machine.succeed(f"${fcMatch} -f '%{{family}}' {quote(pattern)}")
              assert family in matched.split(","), f"{pattern} matched {matched}, not {family}"

      with subtest("${user}'s session runs PipeWire, its PulseAudio server and WirePlumber"):
          uid = machine.succeed("id -u ${user}").strip()
          machine.succeed(f"systemctl start user@{uid}.service")

          def as_user(command: str) -> str:
              return f"runuser -u ${user} -- env XDG_RUNTIME_DIR=/run/user/{uid} DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus {command}"

          machine.wait_until_succeeds(as_user("${pactl} info") + " | grep -q 'Server Name: PulseAudio (on PipeWire'", timeout=timedelta(minutes=1))
          machine.wait_until_succeeds(as_user("systemctl --user is-active pipewire.service wireplumber.service"), timeout=timedelta(minutes=1))

      with subtest("Luciole opens folders and handles Umbriel's FileChooser portal"):
          machine.succeed("luciole --version")
          handler = machine.succeed("runuser -l ${user} -c '${gio} mime inode/directory'")
          assert "dev.noctalia.luciole.desktop" in handler.splitlines()[0], handler
          activatable = machine.succeed(as_user("busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ListActivatableNames"))
          for name in ["org.freedesktop.FileManager1", "org.freedesktop.impl.portal.desktop.luciole"]:
              assert f'"{name}"' in activatable, activatable
          _, log = machine.execute(as_user("systemd-run --user --pipe --wait --quiet --setenv=XDG_CURRENT_DESKTOP=umbriel timeout 10 ${pkgs.xdg-desktop-portal}/libexec/xdg-desktop-portal --verbose --replace") + " 2>&1")
          assert "Using luciole.portal for org.freedesktop.impl.portal.FileChooser" in log, log
    '';
}
