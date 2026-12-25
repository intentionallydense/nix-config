# nix-config

NixOS flake for **tin** — a Hetzner Cloud VPS (x86_64-linux) serving a personal
media/photo/matrix stack. Media services are tailnet-only; Matrix exposes 80/443.

This repo used to manage a multi-host fleet (carbon, silicon, germanium); that
layout is preserved at the [`fleet-final`](../../tree/fleet-final) tag. Naming
follows the periodic table: hosts are group 14, usernames are group 17 halides.

## What runs here

- **Immich** — photo library (inlined in `configuration.nix`)
- **Navidrome / slskd / music-shelf** — music streaming, Soulseek, search UI
  (`modules/music`)
- **Jellyfin / Radarr / Sonarr / Prowlarr / qBittorrent** — films and TV
  (`modules/video`)
- **AirVPN namespace** — slskd and qBittorrent's only way out, with forwarded
  ports (`modules/vpn-namespace`)
- **Calibre-Web** — books (`modules/books`)
- **Synapse + mautrix-signal** — Matrix homeserver + Signal bridge; the one
  service exposed on the public NIC, 80/443 (`modules/matrix`)
- **Health alerts** — ntfy notifications + external heartbeat (`modules/alerts`)
- **Backups** — PostgreSQL dumps and restic to B2 (`modules/restic-backup`)

The laptop docks the MP3 player. Its SSH `echo-selection` helper still needs
`/srv/media/music/scripts/mp3-sync`, `mp3-sync-env`, and `~/music_library`.
Server USB sync units, monitoring dashboards, and headless Obsidian are retired.
The old vault replica is retained on disk but no longer syncs after deployment.

## Structure

```
flake.nix                    Inputs: nixpkgs, sops-nix, disko
configuration.nix            Host config (lean headless base; no home-manager)
hardware-configuration.nix   Hetzner KVM/virtio
disko.nix                    Disk layout (applied by nixos-anywhere at install)
fish.nix                     Interactive shell, system-level
modules/                     One directory per service (+ nix-ld)
scripts/                     Auxiliary scripts (vast.ai onstart)
secrets/secrets.yaml         sops-encrypted (age); .sops.yaml has recipients
docs/                        tin migration notes
```

## Deploying

Built on tin itself:

```
sudo nixos-rebuild switch --flake .#tin
```

Secrets decrypt at activation via the host SSH key
(`/etc/ssh/ssh_host_ed25519_key` → age). On-box editing works with a user age
key in `~/.config/sops/age/keys.txt` (`sops secrets/secrets.yaml`).
