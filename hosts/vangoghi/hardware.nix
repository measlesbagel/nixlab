{ lib, pkgs, ... }:
{
  # Acer Spin SP513-52N: i5-8250U, UHD 620 (i915), QCA6174 Wi-Fi (ath10k_pci),
  # ELAN Wacom AES 1.0 digitizer (04f3:2560), HID 3D accelerometer (iio).
  boot.initrd.availableKernelModules = [
    "ahci"
    "xhci_pci"
    "sd_mod"
    "rtsx_usb_sdmmc"
  ];
  boot.kernelModules = [
    "kvm-intel"
    "iTCO_wdt"
  ];
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "60s";
    RebootWatchdogSec = "5min";
  };

  hardware = {
    cpu.intel.updateMicrocode = lib.mkDefault true;
    graphics = {
      enable = true;
      extraPackages = [ pkgs.intel-media-driver ];
    };
    # Drives 360-degree screen rotation from the HID accelerometer.
    sensor.iio.enable = true;
  };
}
