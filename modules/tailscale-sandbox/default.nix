# tailscale-sandbox: confine tailscaled, which otherwise runs as unrestricted
# root (systemd-analyze security: 9.6 UNSAFE). A future bug in it, such as the
# privilege escalation pre-announced on 2026-10-23, should land in a small box
# instead of handing out root on tin.
#
# This only works because Tailscale SSH is off (configuration.nix): SSH needed
# to start shells as any user, which rules out most of what's below. Don't
# turn --ssh back on without removing this module.
#
# What tailscaled still needs as a tailnet client:
#   - /dev/net/tun, plus CAP_NET_ADMIN/CAP_NET_RAW for the interface, routes
#     and its iptables (nf_tables) chains;
#   - its own state, cache and runtime directories (systemd grants those);
#   - DNS: via systemd-resolved over D-Bus, enabled here. With openresolv it
#     had to rewrite /etc/resolv.conf, which a read-only /etc can't allow.
#     resolved also means a stopped tailscaled no longer breaks DNS for the
#     whole box: only tailnet names go to 100.100.100.100.
#
# If Tailscale misbehaves after a change here, `journalctl -u tailscaled` shows
# the denied operation (EPERM from a filtered syscall, or a read-only path).
#
# Used by: tin.
{ ... }:
{
  services.resolved.enable = true;

  systemd.services.tailscaled.serviceConfig = {
    CapabilityBoundingSet = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
    NoNewPrivileges = true;

    DevicePolicy = "closed";
    DeviceAllow = [ "/dev/net/tun rw" ];

    ProtectSystem = "strict"; # state/cache/runtime dirs stay writable
    ProtectHome = true;
    PrivateTmp = true;

    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;

    RestrictAddressFamilies = [
      "AF_UNIX" # D-Bus (resolved), LocalAPI socket
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK" # routes, links, nf_tables
      "AF_PACKET" # disco on raw sockets
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" ];
    SystemCallErrorNumber = "EPERM"; # fail the call, don't kill the daemon
  };
}
