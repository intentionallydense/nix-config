# AirVPN egress for tin's P2P traffic: a network namespace, "vpn", whose only
# route out is a WireGuard interface to AirVPN. slskd (Soulseek) and
# qBittorrent (modules/video) run inside it; nothing else on tin is affected.
#
# Why a namespace: the WireGuard interface is created in the main namespace and
# then moved in, so its encrypted UDP leaves through tin's NIC while everything
# the services inside send goes through the tunnel. With the tunnel down there
# is no other route, so they go offline rather than out of tin's Hetzner
# address (Hetzner acts on copyright notices). DNS inside goes to AirVPN's
# resolver through the tunnel, and the services can't reach nscd or
# systemd-resolved on the host side.
#
# Why AirVPN (2026-12-25, replacing Mullvad + wireproxy): forwarded ports, so
# slskd and qBittorrent are connectable and can share/seed properly. Mullvad
# dropped port forwarding in 2023. wireproxy also leaked memory (1G cap,
# restarts every few days) and its SOCKS5 carried TCP only.
#
# A veth pair (10.200.200.1 host <-> 10.200.200.2 namespace) carries only web
# UIs/APIs. slskd's API stays at localhost:5030 (and tin's tailnet address
# :5030) through a systemd-socket-proxyd forwarder, so music-shelf,
# music-import, hunt-missing and the slskd watchdog needed no change.
#
# Until `tunnel` is set: no namespace, qBittorrent off, and slskd firewalled to
# loopback (web UI only), so it can't reach Soulseek from tin's own address.
#
# Setup, by Sylvia (AirVPN Client Area):
#   1. Config Generator → WireGuard, one device for tin, a server or country.
#      From the .conf: PrivateKey and PresharedKey go into sops as
#      airvpn/private_key and airvpn/preshared_key; Address, DNS, MTU, peer
#      PublicKey and Endpoint go into `tunnel` below (not secret).
#   2. Ports → forward two TCP+UDP ports to that device; put them in
#      tunnel.ports below (slskd, torrent).
#
# Used by: tin (with modules/music and modules/video).
{ config, lib, pkgs, ... }:
let
  tunnel = {
    # AirVPN device "Default", WireGuard config generated 2026-12-25.
    addresses = [ "10.151.159.194/32" "fd7d:76ee:e68f:a993:ff11:3ec5:4aa3:2370/128" ];
    dns = "10.128.0.1";
    mtu = 1320;
    # The .conf said america3; europe3 is the same entry for the European
    # servers, much nearer tin. If the handshake never completes, try america3.
    publicKey = "PyLCXAQT8KkM4T+dUsOQfn+Ub3pGxfGlxkIApuig+hk=";
    endpoint = "europe3.vpn.airdns.org:1637";
    # Client Area -> Ports, TCP+UDP, local port = remote port.
    ports = { slskd = 13030; torrent = 21605; };
  };

  ready = tunnel != null;
  ns = "vpn";
  hostVeth = "veth-vpn";
  nsVeth = "veth-vpn-ns";
  hostIp = "10.200.200.1";
  nsIp = "10.200.200.2";
  tailnetIps = [ "100.65.236.26" "[fd7a:115c:a1e0::635:ec1b]" ];

  ip = "${pkgs.iproute2}/bin/ip";
  wg = "${pkgs.wireguard-tools}/bin/wg";

  up = pkgs.writeShellScript "vpn-namespace-up" ''
    set -euo pipefail
    # Clear leftovers from an unclean stop.
    ${ip} netns del ${ns} 2>/dev/null || true
    ${ip} link del ${hostVeth} 2>/dev/null || true
    ${ip} link del wg-vpn 2>/dev/null || true

    ${ip} netns add ${ns}
    ${ip} -n ${ns} link set lo up

    # Created here, then moved: the UDP socket stays in the main namespace.
    ${ip} link add wg-vpn type wireguard
    ${ip} link set wg-vpn netns ${ns}
    ${ip} netns exec ${ns} ${wg} set wg-vpn \
      private-key ${config.sops.secrets."airvpn/private_key".path} \
      peer ${tunnel.publicKey} \
      preshared-key ${config.sops.secrets."airvpn/preshared_key".path} \
      endpoint ${tunnel.endpoint} \
      allowed-ips 0.0.0.0/0,::/0 \
      persistent-keepalive 15
    ${lib.concatMapStrings (a: ''
      ${ip} -n ${ns} addr add ${a} dev wg-vpn
    '') tunnel.addresses}
    ${ip} -n ${ns} link set wg-vpn mtu ${toString tunnel.mtu} up
    ${ip} -n ${ns} -4 route add default dev wg-vpn
    ${ip} -n ${ns} -6 route add default dev wg-vpn

    # Web UI/API path, host <-> namespace only.
    ${ip} link add ${hostVeth} type veth peer name ${nsVeth}
    ${ip} link set ${nsVeth} netns ${ns}
    ${ip} addr add ${hostIp}/30 dev ${hostVeth}
    ${ip} link set ${hostVeth} up
    ${ip} -n ${ns} addr add ${nsIp}/30 dev ${nsVeth}
    ${ip} -n ${ns} link set ${nsVeth} up
  '';
  down = pkgs.writeShellScript "vpn-namespace-down" ''
    ${ip} link del ${hostVeth} 2>/dev/null || true
    ${ip} netns del ${ns} 2>/dev/null || true
  '';

  resolvConf = pkgs.writeText "vpn-resolv.conf" ''
    nameserver ${tunnel.dns}
  '';
  # tin's nsswitch asks systemd-resolved first ("resolve [!UNAVAIL=return]").
  # With /run/systemd/resolve made inaccessible below, nss-resolve answered
  # TRYAGAIN rather than UNAVAIL, so lookups stopped there and never reached
  # the tunnel's DNS (slskd: "Failed to resolve address 'vps.slsknet.org':
  # Resource temporarily unavailable", 2026-12-26). Services in the namespace
  # get hosts: files dns instead; the rest as on the host.
  nsswitchConf = pkgs.writeText "vpn-nsswitch.conf" ''
    passwd:    files systemd
    group:     files [success=merge] systemd
    shadow:    files systemd
    hosts:     files dns
    networks:  files
    ethers:    files
    services:  files
    protocols: files
    rpc:       files
  '';
in
{
  options.vpnNamespace = {
    ready = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      default = ready;
      description = "Whether the AirVPN namespace is configured (tunnel set).";
    };
    nsIp = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = nsIp;
      description = "Address of the namespace end of the veth, for web UIs/APIs.";
    };
    hostIp = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = hostIp;
      description = "Address of the host end of the veth (what services inside see nginx as).";
    };
    torrentPort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      readOnly = true;
      default = if ready then tunnel.ports.torrent else null;
      description = "AirVPN forwarded port for qBittorrent.";
    };
    serviceConfig = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      description = "Unit settings that put a service in the namespace; merge into systemd.services.<name>.";
      default = lib.optionalAttrs ready {
        bindsTo = [ "vpn-namespace.service" ]; # namespace gone -> service stops
        after = [ "vpn-namespace.service" ];
        serviceConfig = {
          NetworkNamespacePath = "/run/netns/${ns}";
          BindReadOnlyPaths = [
            "${resolvConf}:/etc/resolv.conf"
            "${nsswitchConf}:/etc/nsswitch.conf"
          ];
          # No host-side resolvers: name lookups must use the tunnel's DNS.
          # Only resolved's sockets, not the directory: /etc/resolv.conf is a
          # symlink to /run/systemd/resolve/stub-resolv.conf, so hiding the
          # directory hid the resolv.conf bound above too (2026-12-26).
          InaccessiblePaths = [
            "-/run/nscd"
            "-/run/systemd/resolve/io.systemd.Resolve"
            "-/run/systemd/resolve/io.systemd.Resolve.Monitor"
          ];
        };
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf ready {
      sops.secrets."airvpn/private_key" = { }; # root-only; read by vpn-namespace-up
      sops.secrets."airvpn/preshared_key" = { };

      systemd.services.vpn-namespace = {
        description = "Network namespace ${ns}: AirVPN WireGuard as its only way out";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = up;
          ExecStop = down;
        };
      };

      # --- slskd inside the namespace ---
      systemd.services.slskd = lib.mkMerge [
        config.vpnNamespace.serviceConfig
        {
          # No ip_address key in the module's YAML, so the env var applies.
          environment.SLSKD_HTTP_IP_ADDRESS = nsIp;
        }
      ];
      # Not via SLSKD_SLSK_LISTEN_PORT: the module writes listen_port (default
      # 50300) into slskd's YAML, and slskd lets the YAML win over env vars.
      services.slskd.settings.soulseek.listen_port = tunnel.ports.slskd;

      # localhost:5030 and tailnet :5030 -> slskd in the namespace, as before.
      systemd.sockets.slskd-web-proxy = {
        description = "slskd web UI/API forwarder (host -> vpn namespace)";
        wantedBy = [ "sockets.target" ];
        listenStreams = [ "127.0.0.1:5030" ] ++ map (a: "${a}:5030") tailnetIps;
        socketConfig.FreeBind = true; # tailscale0 may come up later
      };
      systemd.services.slskd-web-proxy = {
        description = "slskd web UI/API forwarder (host -> vpn namespace)";
        requires = [ "slskd-web-proxy.socket" ];
        after = [ "slskd-web-proxy.socket" ];
        serviceConfig = {
          ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd ${nsIp}:5030";
          DynamicUser = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          NoNewPrivileges = true;
          RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        };
      };
    })

    (lib.mkIf (!ready) {
      # No tunnel: slskd may serve its web UI but must not reach Soulseek
      # from tin's own address.
      systemd.services.slskd.serviceConfig = {
        IPAddressDeny = "any";
        IPAddressAllow = [ "localhost" "100.64.0.0/10" "fd7a:115c:a1e0::/48" ];
      };
      warnings = [
        "modules/vpn-namespace: no AirVPN tunnel set, so slskd is offline (web UI only) and qBittorrent is off."
      ];
    })
  ];
}
