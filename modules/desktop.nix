# The workstation's Wayland desktop: Umbriel and the Noctalia shell, behind
# greetd's Noctalia greeter. Their configs stay in the user's home, where
# Noctalia and the user's tools rewrite them.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  user = "measles";
  inherit (config.fonts.fontconfig) defaultFonts;
  luciole = inputs.luciole.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  programs.umbriel.enable = true;
  # No unit of its own: Umbriel's autostart runs it, and a second instance
  # would contend for org.freedesktop.Notifications.
  programs.noctalia.enable = true;

  services.displayManager.noctalia-greeter.enable = true;

  # greetd's PAM stack is login's, which this unlocks the keyring in.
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

  # Umbriel's portal config already prefers Luciole for Open/Save dialogs.
  # extraPortals also installs it, with its D-Bus services (FileManager1 too).
  xdg.portal.extraPortals = [ luciole ];
  xdg.mime.defaultApplications."inode/directory" = "dev.noctalia.luciole.desktop";

  # What Noctalia's panels and Luciole talk to.
  services.upower.enable = true;
  services.power-profiles-daemon.enable = true;
  services.udisks2.enable = true;
  services.gvfs.enable = true;

  services.flatpak.enable = true;

  # `op` unlocks through the GUI, which needs a polkit owner; provisioning
  # (docs/provisioning.md) runs `op` here.
  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ user ];
  };

  # Prebuilt tools in ~/.local/bin expect /lib64/ld-linux-x86-64.so.2.
  programs.nix-ld.enable = true;

  virtualisation.podman.enable = true;

  environment.systemPackages = with pkgs; [
    adw-gtk3
    adwaita-icon-theme
    kdePackages.qt6ct
    wl-clipboard
  ];

  fonts = {
    packages = with pkgs; [
      noto-fonts
      noto-fonts-cjk-sans
      noto-fonts-color-emoji
      cantarell-fonts
      dejavu_fonts
      liberation_ttf
      open-sans
      font-awesome
      nerd-fonts.jetbrains-mono
      nerd-fonts._0xproto
      nerd-fonts.agave
      nerd-fonts.meslo-lg
      nerd-fonts.monaspace
      nerd-fonts.symbols-only
    ];
    fontconfig.defaultFonts = {
      sansSerif = [ "Noto Sans" ];
      serif = [ "Noto Serif" ];
      monospace = [ "Noto Sans Mono" ];
      emoji = [ "Noto Color Emoji" ];
    };
  };

  homelab.vmTest.checks.desktop =
    let
      fcMatch = lib.getExe' pkgs.fontconfig "fc-match";
      pactl = lib.getExe' pkgs.pulseaudio "pactl";
      gio = lib.getExe' pkgs.glib "gio";
    in
    # Umbriel and Noctalia are not started: SceneFX needs a DRM render node,
    # which the VM lacks.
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
              "JetBrainsMono Nerd Font Mono": "JetBrainsMono Nerd Font Mono",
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

      with subtest("Luciole opens folders, Show in folder and, under Umbriel, Open/Save dialogs"):
          machine.succeed("luciole --version")
          handler = machine.succeed("runuser -l ${user} -c '${gio} mime inode/directory'")
          assert "dev.noctalia.luciole.desktop" in handler.splitlines()[0], handler
          activatable = machine.succeed(as_user("busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ListActivatableNames"))
          for name in ["org.freedesktop.FileManager1", "org.freedesktop.impl.portal.desktop.luciole"]:
              assert f'"{name}"' in activatable, activatable
          # The portal runs until timeout stops it, logging its backend choice first.
          _, log = machine.execute(as_user("systemd-run --user --pipe --wait --quiet --setenv=XDG_CURRENT_DESKTOP=umbriel timeout 10 ${pkgs.xdg-desktop-portal}/libexec/xdg-desktop-portal --verbose --replace") + " 2>&1")
          assert "Using luciole.portal for org.freedesktop.impl.portal.FileChooser" in log, log

      with subtest("Umbriel's portal preference is on xdg-desktop-portal's data path"):
          machine.succeed("grep -qx 'default=umbriel;gtk' /run/current-system/sw/share/xdg-desktop-portal/umbriel-portals.conf")
    '';
}
