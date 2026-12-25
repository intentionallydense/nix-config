# inventory: a daily list of what tin runs, and which versions, written into
# grokbot's share (/srv/grokbot/share/inventory) so grokbot can check it
# against upstream releases and security advisories.
#
# Runs as the user (it reads ~/.local and the user's nix profile; the home is
# 0700) with write access to the inventory directory only. The `key` list
# below is the part that needs upkeep: add a service here when you add it to
# tin. Everything else is derived from the running system's closure.
#
# Disclosure: the file tells grokbot (an untrusted lab box) exactly which
# versions tin runs. Most of it is already public: this repo is public and
# flake.lock pins nixpkgs. What isn't public is the tools outside Nix and the
# pending-reboot flag. Whatever grokbot reports back is untrusted input: check
# a claimed advisory at its source before acting on it.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  outDir = "/srv/grokbot/share/inventory";

  # exposure: internet = reachable from the public internet; tailnet = only
  # over Tailscale; outbound = makes connections out but takes none in;
  # local = no network surface of its own; base = everything relies on it.
  key = [
    { pname = "linux"; exposure = "base"; role = "kernel"; }
    { pname = "glibc"; exposure = "base"; role = "C library"; }
    { pname = "systemd"; exposure = "base"; role = "init, journald, resolved"; }
    { pname = "openssl"; exposure = "base"; role = "TLS for most services"; }
    { pname = "sudo"; exposure = "local"; role = "privilege escalation for the admin"; }
    { pname = "nix"; exposure = "local"; role = "package manager, root daemon"; }
    { pname = "nginx"; exposure = "internet"; role = "reverse proxy (public: Matrix only; rest tailnet-only)"; }
    { pname = "matrix-synapse"; exposure = "internet"; role = "Matrix homeserver, behind nginx"; }
    { pname = "mautrix-signal"; exposure = "outbound"; role = "Matrix-Signal bridge"; }
    { pname = "tailscale"; exposure = "internet"; role = "VPN everything else sits behind; tailscaled runs as root"; }
    { pname = "openssh"; exposure = "tailnet"; role = "SSH logins, grokbot SFTP"; }
    { pname = "immich"; exposure = "tailnet"; role = "photo server"; }
    { pname = "immich-machine-learning"; exposure = "local"; role = "Immich's ML worker"; }
    { pname = "navidrome"; exposure = "tailnet"; role = "music server"; }
    { pname = "calibre-web"; exposure = "tailnet"; role = "ebook server"; }
    { pname = "calibre"; exposure = "local"; role = "ebook conversion"; }
    { pname = "slskd"; exposure = "internet"; role = "Soulseek client, in the AirVPN namespace (forwarded port, parses untrusted peers)"; }
    { pname = "qbittorrent-nox"; exposure = "internet"; role = "BitTorrent client, in the AirVPN namespace (forwarded port, parses untrusted peers)"; }
    { pname = "wireguard-tools"; exposure = "local"; role = "sets up the AirVPN tunnel (modules/vpn-namespace)"; }
    { pname = "jellyfin"; exposure = "tailnet"; role = "video server (parses untrusted media files)"; }
    { pname = "radarr"; exposure = "outbound"; role = "film library manager"; }
    { pname = "sonarr"; exposure = "outbound"; role = "TV library manager"; }
    { pname = "prowlarr"; exposure = "outbound"; role = "indexer manager (fetches untrusted sites)"; }
    { pname = "flaresolverr"; exposure = "outbound"; role = "headless Chromium for Prowlarr past Cloudflare (renders untrusted pages)"; }
    { pname = "postgresql"; exposure = "local"; role = "database (Immich, Synapse)"; }
    { pname = "redis"; exposure = "local"; role = "Immich cache"; }
    { pname = "lego"; exposure = "outbound"; role = "ACME certificates"; }
    { pname = "restic"; exposure = "outbound"; role = "backups to B2"; }
    { pname = "docker"; exposure = "local"; role = "rootless Docker (user service)"; }
    { pname = "nodejs"; exposure = "local"; role = "runtime for agent tools"; }
    { pname = "python3"; exposure = "local"; role = "runtime for local services"; }
    { pname = "ffmpeg"; exposure = "local"; role = "media transcoding (parses untrusted files)"; }
    { pname = "ffmpeg-headless"; exposure = "local"; role = "media transcoding (parses untrusted files)"; }
    { pname = "imagemagick"; exposure = "local"; role = "image processing (parses untrusted files)"; }
    { pname = "libwebp"; exposure = "local"; role = "image decoding (parses untrusted files)"; }
    { pname = "yt-dlp"; exposure = "outbound"; role = "video downloader (fetches and parses untrusted sites)"; }
    { pname = "gallery-dl"; exposure = "outbound"; role = "image downloader (fetches and parses untrusted sites)"; }
    # nixpkgs names it perl5.x.y-Image-ExifTool; `match` is a regex on the store name.
    { pname = "exiftool"; match = "^perl[0-9.]+-Image-ExifTool$"; exposure = "local"; role = "metadata reader (parses untrusted files)"; }
    { pname = "chromium"; exposure = "outbound"; role = "headless browser for agents (renders untrusted pages)"; }
  ];

  # Services written for tin itself; nothing upstream to compare against.
  local = [ "agent-board" "forecasts" "loom" "personal-app" "music-shelf" "swarmwatch" "slskd-watchdog" ];

  readme = ''
    # tin inventory

    tin regenerates these files every morning (about 05:30 UK time):

    - `tin.md`: the summary. NixOS and nixpkgs revision, running kernel, the
      key software with versions and network exposure, tools installed
      outside Nix, and tin's own code.
    - `tin-packages.tsv`: every package in tin's running system and the
      user's nix profile, as `package<TAB>versions<TAB>profile-only versions`.
      A package can appear in more than one version; all of them are
      installed. The third column lists versions that exist only in the
      user's nix profile: a system update (a new nixpkgs revision) does not
      touch those, they need `nix profile upgrade` or removal. It is usually
      empty.

    Exposure: `internet` is reachable from the public internet, `tailnet`
    only over Tailscale, `outbound` connects out but accepts nothing,
    `local` has no network surface of its own, and `base` is the system
    every service relies on.

    Most packages come from nixpkgs at the revision in `tin.md`. nixpkgs
    often backports security fixes without changing the version number, so
    a version that matches a vulnerable range might already be patched.
    Name the advisory, so it can be checked against nixpkgs.
  '';

  configFile = pkgs.writeText "tin-inventory.json"
    (builtins.toJSON { inherit key local readme; });

  script = pkgs.writers.writePython3 "tin-inventory"
    { flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./tin-inventory.py);
in
{
  systemd.tmpfiles.rules = [
    "d ${outDir} 2750 ${username} grokshare -" # grokbot reads, can't write
  ];

  systemd.services.tin-inventory = {
    description = "Write tin's software inventory for grokbot";
    path = [ pkgs.nix "/run/current-system/sw" ];
    serviceConfig = {
      Type = "oneshot";
      User = username;
      Group = "grokshare";
      UMask = "0027";
      ExecStart = "${script} ${configFile} ${outDir}";
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      ReadWritePaths = [ outDir ];
      PrivateTmp = true;
      NoNewPrivileges = true;
      PrivateNetwork = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
    };
  };

  systemd.timers.tin-inventory = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "05:30";
      Persistent = true;
    };
  };
}
