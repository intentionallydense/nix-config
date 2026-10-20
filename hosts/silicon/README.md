# silicon

Old HP prebuilt (AMD Ryzen 7) at the parents' house, NixOS, headless. Role:
tin's second/backup box — off-site restic copy, restore drills, bulk media
storage, GPU jobs. Not public-facing; reached over Tailscale (and key-only
SSH on the home LAN as a fallback).

## Hardware (surveyed 2026-10-20)

HP Pavilion Gaming Desktop 690-00xx (board 8433): Ryzen 7 1700 (8C/16T),
16 GB RAM, Radeon RX 550 (entry-level; not useful for ML), Realtek RTL8821CE
Wi-Fi (on Wi-Fi for now) + RTL8111 gigabit Ethernet (no cable yet).

**Only disk: the stock 1 TB Seagate ST1000DM003 spinning HDD.** SMART:
~2,800 uncorrectable read errors on a single sector, plus a failed short
self-test, all at 4,605 power-on hours. At install (~5,190 h) there were 0
pending and 0 reallocated sectors, so it seems to have recovered, but it's
untrusted. B2 stays the backup of record until this is fixed.

## To do (next visit)

- [ ] **Add an SSD for the system** (a 500 GB–1 TB SATA SSD, ~£30–40, is
      fine), then reinstall onto it (repin `disko.nix`, rerun nixos-anywhere).
- [ ] **New HDD for backup storage** before silicon holds a backup copy;
      retire or demote the Seagate.
- [ ] Ethernet if at all possible (powerline adapter or a long cable);
      Wi-Fi is OK for nightly backups but slower and flakier.
- [ ] BIOS: confirm "after power loss → on" took.

## Install (from scratch)

1. On tin: `nix build .#silicon-installer -o ~/silicon-installer`
   (minimal NixOS ISO + Tailscale + the `adminKeys` from `flake.nix`).
2. Copy the ISO to the laptop and write it to a USB stick:
   `scp tin:silicon-installer/iso/silicon-installer.iso .` then
   `sudo dd if=silicon-installer.iso of=/dev/sdX bs=4M status=progress oflag=sync`
   (macOS: `/dev/rdiskN`, `bs=4m`, no `oflag`).
3. At the PC: plug in Ethernet if possible (else Wi-Fi via `nmtui` at step 4). F10 → BIOS: Secure Boot **off**, restore on
   AC power loss **on**. Reboot, F9 → boot the USB.
4. At the text prompt: `sudo nmtui` if on Wi-Fi, then `sudo tailscale up --qr`, approve the link on another device.
5. From tin, check the disks (`ssh root@silicon-installer lsblk -o NAME,SIZE,MODEL,SERIAL`),
   pin the system disk in `disko.nix`, then:

   ```
   ssh root@silicon-installer nixos-facter > hosts/silicon/facter.json
   ```

   then stage the installer's Wi-Fi profile and Tailscale identity so the
   installed system comes up online with no keyboard (this is what was done
   on 2026-10-20). Stage them in a private tmpfs dir, never in the repo, and
   **chmod the parent dirs (`.`, `etc`, `var`, `var/lib`, `etc/NetworkManager`)
   to 755**: nixos-anywhere copies modes verbatim, and a 0700 `/` or `/etc`
   breaks the system.

   ```
   ssh root@silicon-installer 'tar -C / -cf - etc/NetworkManager/system-connections var/lib/tailscale/tailscaled.state' | tar -C $S -xpf -
   nix run github:nix-community/nixos-anywhere -- \
     --flake .#silicon --phases disko,install \
     --extra-files $S --target-host root@silicon-installer
   ```

   This wipes the disk. Before rebooting, check `efibootmgr` on the target
   lists "Linux Boot Manager" first, then `ssh root@silicon-installer reboot`
   and pull the USB stick. Tailscale renames the node `silicon-installer` →
   `silicon` by itself (rename it in the admin page if it doesn't).
6. Without staged state: at the console after reboot, `sudo nmtui`, then
   `sudo tailscale up --qr`.

## Deploy

From tin: `nixos-rebuild switch --flake .#silicon --target-host root@silicon`.
