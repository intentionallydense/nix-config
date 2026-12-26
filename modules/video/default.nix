# Films and TV: Jellyfin to watch, Radarr (films) and Sonarr (TV) to find and
# file, Prowlarr to keep the indexer list, qBittorrent to download.
#
#   https://jellyfin.intentiondense.net     Jellyfin           127.0.0.1:8096
#   https://arr.intentiondense.net/radarr/   Radarr             127.0.0.1:7878
#   https://arr.intentiondense.net/sonarr/   Sonarr             127.0.0.1:8989
#   https://arr.intentiondense.net/prowlarr/ Prowlarr           127.0.0.1:9696
#   https://arr.intentiondense.net/qbittorrent/ qBittorrent     10.200.200.2:8080
# (nginx vhosts in modules/tailnet-https, tailnet-only like the others.)
#
# Library: ${libraryDir}/{movies,tv}, finished downloads in
# ${libraryDir}/downloads. Same filesystem on purpose: Radarr/Sonarr hardlink a
# finished download into the library where they can, so a file that is still
# seeding takes its space once, not twice. Unfinished downloads stay on the
# local media volume (${localDir}/downloads/.incomplete): torrents write in
# small random pieces, which is slow over a network mount. Not in the restic
# backup (films can be fetched again; restic lists /srv/media/{music,books}).
#
# --- Storage Box ---
# Once `box` below is set, ${libraryDir} is a Hetzner Storage Box mounted over
# SMB at /srv/video (1 TB for a few euros, vs ~80 GB left on the volume).
# Ownership on the mount is fixed by the mount options: everything shows as
# ${username}:media, group-writable, which is what the media services need.
# Jellyfin can't watch a network mount for changes; Radarr/Sonarr tell it to
# rescan after an import (Settings -> Connect -> Jellyfin).
#
# Setup, by Sylvia (Hetzner Console -> Storage Boxes):
#   1. Buy one in the same location as tin. Settings: SMB on, "External
#      reachability" off (reachable from Hetzner's network only).
#   2. Host and share go into `box` below. (A sub-account limited to one
#      folder would also work: its own host and share, same steps.)
#   3. The login goes into sops as storagebox/video_credentials, a two-line
#      value:
#        username=uNNNNNN
#        password=...
#   4. movies/, tv/ and downloads/ made in the share by hand (SSH, port 23).
#
# --- Torrent traffic ---
# qBittorrent runs in the AirVPN network namespace (modules/vpn-namespace),
# whose only way out is the tunnel, so it never sends from tin's Hetzner
# address. It is off until that module's tunnel is set. Its web UI/API is at
# 10.200.200.2:8080 over the namespace's veth (nginx, Radarr, Sonarr), and its
# listening port is the AirVPN forwarded one, so it can seed.
#
# Used by: tin.
{ config, lib, pkgs, username, ... }:
let
  # Storage Box (5 TB), bought 2026-12-26; main account, the library is its
  # video/ folder ("backup" is the main account's SMB share). null turns the
  # mount off and puts the library back on the local volume.
  box = { host = "u763764.your-storagebox.de"; share = "backup/video"; };
  boxReady = box != null;

  localDir = "/srv/media/video";
  libraryDir = if boxReady then "/srv/video" else localDir;
  mounts = [ "/srv/media" ] ++ lib.optional boxReady "/srv/video";

  vpn = config.vpnNamespace;
  qbitPort = 8080;

  # Settings qBittorrent must keep, set on every start. Everything else
  # (password, speed limits, categories) is kept as set in the web UI: the
  # nixpkgs serverConfig option rewrites the whole file each start, which
  # would throw the web UI password away.
  qbitEnforce = pkgs.writeShellScript "qbittorrent-enforce-settings" ''
    set -eu
    conf="/var/lib/qBittorrent/qBittorrent/config/qBittorrent.conf"
    set_() { ${pkgs.crudini}/bin/crudini --set "$conf" "$1" "$2" "$3"; }
    touch "$conf"
    set_ LegalNotice Accepted true
    set_ Preferences 'WebUI\Address' ${vpn.nsIp}
    set_ Preferences 'WebUI\Port' ${toString qbitPort}
    # nginx reaches it from the host end of the veth; trust its X-Forwarded-For.
    set_ Preferences 'WebUI\ReverseProxySupportEnabled' true
    set_ Preferences 'WebUI\TrustedReverseProxiesList' ${vpn.hostIp}
    # Second layer behind the namespace: bind torrent traffic to the tunnel.
    set_ BitTorrent 'Session\Interface' wg-vpn
    set_ BitTorrent 'Session\InterfaceName' wg-vpn
    set_ BitTorrent 'Session\DefaultSavePath' ${libraryDir}/downloads
    set_ BitTorrent 'Session\TempPathEnabled' true
    set_ BitTorrent 'Session\TempPath' ${localDir}/downloads/.incomplete
  '';

  # Jellyfin binds every interface unless told otherwise; seed network.xml on
  # first start so it listens on loopback only (nginx is the way in) and
  # doesn't answer LAN discovery. Seeded once, not enforced: after that the
  # dashboard owns the file.
  jellyfinNetworkXml = pkgs.writeText "jellyfin-network.xml" ''
    <?xml version="1.0" encoding="utf-8"?>
    <NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <LocalNetworkAddresses>
        <string>127.0.0.1</string>
      </LocalNetworkAddresses>
      <KnownProxies>
        <string>127.0.0.1</string>
      </KnownProxies>
      <AutoDiscovery>false</AutoDiscovery>
      <EnableUPnP>false</EnableUPnP>
      <EnableRemoteAccess>true</EnableRemoteAccess>
    </NetworkConfiguration>
  '';

  # Radarr/Sonarr/Prowlarr: loopback only, under a path on arr.${domain}, and
  # always asking for a login (nginx's requests come from 127.0.0.1, which the
  # default "disabled for local addresses" would wave through). The method is
  # left to the first-run screen, where the login is created: forcing
  # method = Forms here skipped that screen and left no user to log in as
  # (2026-12-25).
  arrSettings = name: {
    server = {
      bindaddress = "127.0.0.1";
      urlbase = "/${name}";
    };
    auth.required = "Enabled";
  };

  mediaWriter = {
    unitConfig.RequiresMountsFor = mounts;
    # Group-writable output, so the other media services and the library
    # owner can rename, hardlink and delete (cf. slskd in modules/music).
    serviceConfig.UMask = lib.mkForce "0002";
  };
in
lib.mkMerge [
  {
    services.jellyfin = {
      enable = true;
      openFirewall = false;
    };
    systemd.services.jellyfin = {
      unitConfig.RequiresMountsFor = mounts;
      preStart = ''
        if [ ! -e /var/lib/jellyfin/config/network.xml ]; then
          install -m 600 ${jellyfinNetworkXml} /var/lib/jellyfin/config/network.xml
        fi
      '';
    };

    services.radarr = {
      enable = true;
      settings = arrSettings "radarr";
    };
    services.sonarr = {
      enable = true;
      settings = arrSettings "sonarr";
    };
    services.prowlarr = {
      enable = true;
      settings = arrSettings "prowlarr";
    };
    # FlareSolverr: a headless Chromium that gets past Cloudflare's "Just a
    # moment..." check, which several public indexers (EZTV, apibay) show
    # tin's datacenter address. Prowlarr uses it as an indexer proxy for
    # indexers tagged "flaresolverr" (Settings -> Indexers in Prowlarr).
    # Loopback only; it renders untrusted pages, so it stays in the upstream
    # module's DynamicUser sandbox. MemoryMax: Chromium, kept in bounds.
    services.flaresolverr = {
      enable = true;
      port = 8191;
    };
    systemd.services.flaresolverr = {
      environment.HOST = "127.0.0.1";
      serviceConfig.MemoryMax = "1G";
    };

    systemd.services.radarr = mediaWriter;
    systemd.services.sonarr = mediaWriter;

    users.users.jellyfin.extraGroups = [ "media" ];
    users.users.radarr.extraGroups = [ "media" ];
    users.users.sonarr.extraGroups = [ "media" ];

    # Setgid so everything lands group media; owned by the user so Sylvia (and
    # agents as ${username}) can tidy by hand.
    # (On the Storage Box, movies/, tv/ and downloads/ are made once by hand:
    # tmpfiles runs before network mounts.)
    systemd.tmpfiles.rules = [
      "d ${localDir} 2775 ${username} media -"
      "d ${localDir}/downloads 2775 ${username} media -"
      "d ${localDir}/downloads/.incomplete 2775 ${username} media -"
    ] ++ lib.optionals (!boxReady) [
      "d ${localDir}/movies 2775 ${username} media -"
      "d ${localDir}/tv 2775 ${username} media -"
    ];
  }

  (lib.mkIf boxReady {
    sops.secrets."storagebox/video_credentials" = { }; # root-only; read by mount.cifs
    fileSystems."/srv/video" = {
      device = "//${box.host}/${box.share}";
      fsType = "cifs";
      options = [
        "credentials=${config.sops.secrets."storagebox/video_credentials".path}"
        "uid=${username}"
        "gid=media"
        "file_mode=0664"
        "dir_mode=0775"
        "vers=3.1.1"
        "seal" # encrypt in transit, though it never leaves Hetzner's network
        "iocharset=utf8"
        # Like /srv/media: an unreachable box must not stop boot, and the
        # services that need it wait for it (RequiresMountsFor above).
        "nofail"
        "_netdev"
        "x-systemd.mount-timeout=30s"
      ];
    };
  })

  (lib.mkIf vpn.ready {
    services.qbittorrent = {
      enable = true;
      webuiPort = qbitPort;
      torrentingPort = vpn.torrentPort; # AirVPN forwarded port
      # serverConfig left empty on purpose, see qbitEnforce.
    };
    users.users.qbittorrent.extraGroups = [ "media" ];
    systemd.services.qbittorrent = lib.mkMerge [
      mediaWriter
      vpn.serviceConfig
      { serviceConfig.ExecStartPre = [ qbitEnforce ]; }
    ];
  })
]
