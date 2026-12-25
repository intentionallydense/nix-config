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
# Library: ${videoDir}/{movies,tv} on the media volume, downloads in
# ${videoDir}/downloads. Same filesystem on purpose: Radarr/Sonarr hardlink a
# finished download into the library, so a file that is still seeding takes
# its space once, not twice. Not in the restic backup (films can be fetched
# again; restic lists /srv/media/{music,books} by name).
#
# --- Torrent traffic: its own network namespace, Mullvad the only way out ---
# qBittorrent never touches tin's Hetzner address (Hetzner acts on copyright
# notices). It runs in the network namespace "mediavpn", whose only route out
# is a WireGuard interface to Mullvad. The interface is created in the main
# namespace and then moved in, so its encrypted UDP leaves through tin's NIC
# while everything qBittorrent sends goes through the tunnel. If the tunnel is
# down there is no other route, so nothing leaks: this is the safety
# mechanism, and qBittorrent's own interface binding below is only a second
# layer. DNS inside goes to Mullvad's resolver (10.64.0.1) through the tunnel;
# the unit has no AF_UNIX, so it can't reach nscd or systemd-resolved on the
# host side either.
#
# Not the wireproxy SOCKS5 proxy slskd uses (modules/mullvad-egress): that only
# carries TCP, and DHT, uTP and UDP trackers need UDP; a torrent client's
# connection count would also run wireproxy into its 1G memory cap far sooner,
# taking slskd's connection down with it.
#
# A veth pair (10.200.200.1 host <-> 10.200.200.2 namespace) carries only the
# web UI/API: nginx and Radarr/Sonarr reach qBittorrent at 10.200.200.2:8080.
#
# Mullvad has no port forwarding, so qBittorrent is unconnectable: downloads
# work, seeding is weak. Switching to a VPN with a forwarded port (AirVPN) is
# a change to `tunnel` below plus `services.qbittorrent.torrentingPort`.
#
# Needs from Sylvia before the torrent half starts (the rest works without):
#   - a second Mullvad device (one WireGuard key can't serve two tunnels at
#     once, and "Classy Boar" is slskd's); its private key in sops as
#     `wireguard/media`, and the in-tunnel addresses Mullvad assigns it below.
#   - DNS: jellyfin. and arr.intentiondense.net A/AAAA -> tin's tailnet addresses.
#
# Used by: tin.
{ config, lib, pkgs, username, ... }:
let
  videoDir = "/srv/media/video";

  # Mullvad device for the media namespace. null = not set up yet: then the
  # namespace and qBittorrent are left out and everything else still runs.
  tunnel = null;
  # tunnel = {
  #   # Mullvad device "<name>" — in-tunnel addresses assigned to its key.
  #   addresses = [ "10.x.x.x/32" "fc00:bbbb:bbbb:bb01::x:xxxx/128" ];
  #   # ch-zrh-wg-001, the relay modules/mullvad-egress uses.
  #   publicKey = "chvEpRH+05o+ESv8QLzNyY3Phirsym0mUvF03Kt7oCo=";
  #   endpoint = "193.32.127.71:51820";
  # };

  ns = "mediavpn";
  hostVeth = "veth-media"; # host end
  nsVeth = "veth-media-ns"; # namespace end
  hostIp = "10.200.200.1";
  nsIp = "10.200.200.2";
  qbitPort = 8080;

  ip = "${pkgs.iproute2}/bin/ip";
  wg = "${pkgs.wireguard-tools}/bin/wg";

  netnsUp = pkgs.writeShellScript "mediavpn-up" ''
    set -euo pipefail
    # Clear leftovers from an unclean stop.
    ${ip} netns del ${ns} 2>/dev/null || true
    ${ip} link del ${hostVeth} 2>/dev/null || true
    ${ip} link del wg-media 2>/dev/null || true

    ${ip} netns add ${ns}
    ${ip} -n ${ns} link set lo up

    # Created here, then moved: the UDP socket stays in the main namespace.
    ${ip} link add wg-media type wireguard
    ${ip} link set wg-media netns ${ns}
    ${ip} netns exec ${ns} ${wg} set wg-media \
      private-key ${config.sops.secrets."wireguard/media".path} \
      peer ${tunnel.publicKey} \
      endpoint ${tunnel.endpoint} \
      allowed-ips 0.0.0.0/0,::/0 \
      persistent-keepalive 25
    ${lib.concatMapStrings (a: ''
      ${ip} -n ${ns} addr add ${a} dev wg-media
    '') tunnel.addresses}
    ${ip} -n ${ns} link set wg-media up
    ${ip} -n ${ns} -4 route add default dev wg-media
    ${ip} -n ${ns} -6 route add default dev wg-media

    # Web UI/API path, host <-> namespace only.
    ${ip} link add ${hostVeth} type veth peer name ${nsVeth}
    ${ip} link set ${nsVeth} netns ${ns}
    ${ip} addr add ${hostIp}/30 dev ${hostVeth}
    ${ip} link set ${hostVeth} up
    ${ip} -n ${ns} addr add ${nsIp}/30 dev ${nsVeth}
    ${ip} -n ${ns} link set ${nsVeth} up
  '';
  netnsDown = pkgs.writeShellScript "mediavpn-down" ''
    ${ip} link del ${hostVeth} 2>/dev/null || true
    ${ip} netns del ${ns} 2>/dev/null || true
  '';

  # resolv.conf for the namespace: Mullvad's in-tunnel resolver.
  nsResolvConf = pkgs.writeText "mediavpn-resolv.conf" ''
    nameserver 10.64.0.1
  '';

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
    set_ Preferences 'WebUI\Address' ${nsIp}
    set_ Preferences 'WebUI\Port' ${toString qbitPort}
    # nginx reaches it from the host end of the veth; trust its X-Forwarded-For.
    set_ Preferences 'WebUI\ReverseProxySupportEnabled' true
    set_ Preferences 'WebUI\TrustedReverseProxiesList' ${hostIp}
    # Second layer behind the namespace: bind torrent traffic to the tunnel.
    set_ BitTorrent 'Session\Interface' wg-media
    set_ BitTorrent 'Session\InterfaceName' wg-media
    set_ BitTorrent 'Session\DefaultSavePath' ${videoDir}/downloads
    set_ BitTorrent 'Session\TempPathEnabled' true
    set_ BitTorrent 'Session\TempPath' ${videoDir}/downloads/.incomplete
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
  # default "disabled for local addresses" would wave through).
  arrSettings = name: {
    server = {
      bindaddress = "127.0.0.1";
      urlbase = "/${name}";
    };
    auth = {
      method = "Forms";
      required = "Enabled";
    };
  };

  mediaWriter = {
    unitConfig.RequiresMountsFor = [ "/srv/media" ];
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
      unitConfig.RequiresMountsFor = [ "/srv/media" ];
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
    systemd.services.radarr = mediaWriter;
    systemd.services.sonarr = mediaWriter;

    users.users.jellyfin.extraGroups = [ "media" ];
    users.users.radarr.extraGroups = [ "media" ];
    users.users.sonarr.extraGroups = [ "media" ];

    # Setgid so everything lands group media; owned by the user so Sylvia (and
    # agents as ${username}) can tidy by hand.
    systemd.tmpfiles.rules = [
      "d ${videoDir} 2775 ${username} media -"
      "d ${videoDir}/movies 2775 ${username} media -"
      "d ${videoDir}/tv 2775 ${username} media -"
      "d ${videoDir}/downloads 2775 ${username} media -"
      "d ${videoDir}/downloads/.incomplete 2775 ${username} media -"
    ];

    warnings = lib.optional (tunnel == null)
      "modules/video: no Mullvad device set (tunnel = null), so qBittorrent and its namespace are off.";
  }

  (lib.mkIf (tunnel != null) {
    sops.secrets."wireguard/media" = { }; # root-only; read by mediavpn-up

    systemd.services.mediavpn = {
      description = "Network namespace ${ns}: Mullvad WireGuard as its only way out";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = netnsUp;
        ExecStop = netnsDown;
      };
    };

    services.qbittorrent = {
      enable = true;
      webuiPort = qbitPort;
      # serverConfig left empty on purpose, see qbitEnforce.
    };
    users.users.qbittorrent.extraGroups = [ "media" ];
    systemd.services.qbittorrent = lib.mkMerge [
      mediaWriter
      {
        # bindsTo: if the namespace goes, qBittorrent goes with it.
        bindsTo = [ "mediavpn.service" ];
        after = [ "mediavpn.service" ];
        serviceConfig = {
          NetworkNamespacePath = "/run/netns/${ns}";
          BindReadOnlyPaths = [ "${nsResolvConf}:/etc/resolv.conf" ];
          ExecStartPre = [ qbitEnforce ];
          # Already unreachable (no AF_UNIX); said again so it stays so.
          InaccessiblePaths = [ "-/run/nscd" "-/run/systemd/resolve" ];
        };
      }
    ];
  })
]
