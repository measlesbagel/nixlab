{ ... }:
let
  mountOptions = [
    "compress=zstd"
    "noatime"
  ];
in
{
  disko.devices.disk.main = {
    device = "/dev/disk/by-id/ata-Micron_1100_MTFDDAV256TBN_18461F6C89FB";
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        btrfs = {
          size = "100%";
          content = {
            type = "btrfs";
            extraArgs = [ "-f" ];
            # Top level, for btrbk (modules/snapshots.nix).
            mountpoint = "/mnt/btr_pool";
            inherit mountOptions;
            subvolumes = {
              "@root" = {
                mountpoint = "/";
                inherit mountOptions;
              };
              "@nix" = {
                mountpoint = "/nix";
                inherit mountOptions;
              };
              "@home" = {
                mountpoint = "/home";
                inherit mountOptions;
              };
              "@var-lib" = {
                mountpoint = "/var/lib";
                inherit mountOptions;
              };
              "@snapshots" = { };
            };
          };
        };
      };
    };
  };
}
