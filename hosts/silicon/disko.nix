# Disk layout for silicon's system disk, applied by nixos-anywhere at install.
# WIPES THE DISK.
#
# The only drive (2026-10-20) is the stock 1 TB Seagate Barracuda HDD. Its
# SMART log shows ~2,800 read errors on one sector and a failed short
# self-test at 4,605 power-on hours (it's at ~5,190 now), with no pending or
# reallocated sectors since, and an extended self-test passed cleanly at
# 5,190 h. Fine for a secondary backup copy; still plan an SSD for the system
# (see README.md).
{
  disko.devices.disk.main = {
    type = "disk";
    device = "/dev/disk/by-id/ata-ST1000DM003-1SB102_Z9ATH6TH";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          priority = 1;
          type = "EF00";
          size = "1G";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        swap = {
          size = "8G";
          content = {
            type = "swap";
            discardPolicy = "both";
          };
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };
}
