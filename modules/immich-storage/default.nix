# Immich's media (originals, thumbs, encoded video, ~49G on 2026-11-02) lives
# on its own Hetzner volume ("immich", 100G), mounted straight over
# /var/lib/immich so mediaLocation and every path stored in Immich's DB stay
# unchanged. Postgres stays on the local disk (small, latency-sensitive), and
# the nightly dumps cover it.
#
# Separate from the "media" volume on purpose: slskd downloads land there, and
# a runaway download must not be able to fill the disk that photo uploads
# need.
#
# Formatted by hand (mkfs.ext4 -L immich), see migrate.sh beside this file.
# nofail keeps a detached volume from dropping boot into emergency mode, and
# RequiresMountsFor keeps immich-server from writing into an empty
# /var/lib/immich on the root disk and restic from backing up that empty
# directory.
# Used by: tin.
{ lib, ... }:
{
  fileSystems."/var/lib/immich" = {
    device = "/dev/disk/by-id/scsi-0HC_Volume_107344578";
    fsType = "ext4";
    options = [ "nofail" "noatime" ];
  };

  systemd.services = lib.genAttrs [
    "immich-server"
    "restic-backups-tin"
  ] (_: { unitConfig.RequiresMountsFor = [ "/var/lib/immich" ]; });
}
