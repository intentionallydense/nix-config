#!/usr/bin/env bash
# One-shot: move Immich's media from the root disk onto the "immich" volume.
# Run as root (sylvia + sudo) BEFORE deploying the immich-storage module:
#
#   sudo bash /home/iodide/nix-config/modules/immich-storage/migrate.sh
#
# Then deploy, which mounts the volume at /var/lib/immich and starts Immich:
#
#   sudo nixos-rebuild switch --flake /home/iodide/nix-config#tin
#
# The old data is moved aside to /var/lib/immich.old, not deleted. Remove it
# only after checking that Immich works and a nightly backup has run.
#
# Rollback (deploy failed, or Immich looks wrong): stop immich-server, run
# `umount /var/lib/immich`, rmdir it, `mv /var/lib/immich.old /var/lib/immich`,
# and redeploy the previous commit.
set -euo pipefail

DEV=/dev/disk/by-id/scsi-0HC_Volume_107344578
SRC=/var/lib/immich
OLD=/var/lib/immich.old
MNT=/mnt/immich-new

[[ $EUID -eq 0 ]] || { echo "run as root" >&2; exit 1; }
[[ -b $DEV ]] || { echo "volume $DEV not attached" >&2; exit 1; }
[[ -e $OLD ]] && { echo "$OLD already exists; migration already ran?" >&2; exit 1; }
mountpoint -q "$SRC" && { echo "$SRC is already a mount point" >&2; exit 1; }
fs_type=$(blkid -o value -s TYPE "$DEV" 2>/dev/null || true)
fs_label=$(blkid -o value -s LABEL "$DEV" 2>/dev/null || true)
if [[ -z $fs_type ]]; then
  echo "== formatting $DEV (ext4, label immich)"
  mkfs.ext4 -q -L immich "$DEV"
elif [[ $fs_type == ext4 && $fs_label == immich ]]; then
  # A previous run of this script formatted it; rsync below just catches up.
  echo "== $DEV already formatted by this script (ext4, label immich); reusing it"
else
  echo "$DEV already has a different filesystem; refusing to touch it:" >&2
  blkid "$DEV" >&2
  exit 1
fi

echo "== stopping Immich"
systemctl stop immich-server.service immich-machine-learning.service

mkdir -p "$MNT"
mount "$DEV" "$MNT"
trap 'mountpoint -q "$MNT" && umount "$MNT"' EXIT

echo "== copying $SRC -> volume (this takes a while)"
rsync -aHAX --numeric-ids --info=progress2 "$SRC"/ "$MNT"/

# mkfs.ext4 creates /lost+found on the volume; it isn't in the source and
# must not count as a difference.
echo "== verifying copy"
diff_out=$(rsync -aHAXn --numeric-ids --delete --exclude=/lost+found --itemize-changes "$SRC"/ "$MNT"/)
if [[ -n $diff_out ]]; then
  echo "copy differs from source; NOT switching over:" >&2
  echo "$diff_out" | head -20 >&2
  exit 1
fi
echo "files: $(find "$SRC" -type f | wc -l) on disk, $(find "$MNT" -type f | wc -l) on volume"
du -sh "$SRC" "$MNT"

# Mount root takes the old directory's owner and mode (immich:immich 0700).
chown --reference="$SRC" "$MNT"
chmod --reference="$SRC" "$MNT"
umount "$MNT"
trap - EXIT
rmdir "$MNT"

echo "== moving old data aside to $OLD"
mv "$SRC" "$OLD"
install -d -o "$(stat -c %u "$OLD")" -g "$(stat -c %g "$OLD")" -m 0700 "$SRC"

cat <<MSG

Done. Immich is stopped and $SRC is an empty mount point.
Now deploy:  sudo nixos-rebuild switch --flake /home/iodide/nix-config#tin
MSG
