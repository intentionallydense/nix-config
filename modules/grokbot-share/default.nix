# grokbot-share: an SFTP-only directory on tin for grokbot, a tag:lab agent box.
#
# grokbot logs in as the `grokbot` user on port 2222 with its own key and sees
# only /srv/grokbot (chroot), starting in share/: no shell, no forwarding, no
# other files. Port 2222 keeps grokbot apart from the admin logins on port 22
# (the Match blocks below pin each to its own port; Tailscale SSH used to own
# 22, and is now off). It stays closed publicly (not in allowedTCPPorts,
# Hetzner firewall).
# The tailnet policy (docs/tailscale-policy.hujson) lets grokbot reach tin on
# tcp:2222 only.
#
# The user's account shares the directory through the grokshare group; a
# default ACL keeps new files group read/write on both sides.
#
# Whatever grokbot writes is untrusted: data for agents to read, never
# something a service or script on tin runs.
#
# Used by: tin.
{ username, ... }:
let
  root = "/srv/grokbot"; # chroot: must be root-owned and not group/world-writable
  share = "${root}/share";
  key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGXYfhmPWstJGHkm/zthE9hhF5kbJ26f8AWoYxPsbkVQ grokbot@tin";
  port = 2222;
in
{
  users.groups.grokshare = { };
  users.users.grokbot = {
    isSystemUser = true;
    group = "grokshare";
    home = "/var/empty";
    shell = "/run/current-system/sw/bin/nologin"; # internal-sftp needs no shell
    openssh.authorizedKeys.keys = [ key ];
  };
  users.users.${username}.extraGroups = [ "grokshare" ];

  systemd.tmpfiles.rules = [
    "d ${root} 0755 root root -"
    "d ${share} 2770 grokbot grokshare -"
    "a+ ${share} - - - - d:group::rwx,d:mask::rwx,d:other::---"
  ];

  services.openssh = {
    ports = [ 22 port ];
    # Match blocks go last in sshd_config; NixOS appends extraConfig there.
    extraConfig = ''
      # Port ${toString port} is grokbot's only: nobody else logs in on it.
      Match LocalPort ${toString port} User *,!grokbot
        PubkeyAuthentication no
      # ...and grokbot logs in nowhere else.
      Match LocalPort 22 User grokbot
        PubkeyAuthentication no
      Match User grokbot
        ChrootDirectory ${root}
        ForceCommand internal-sftp -d /share -u 0007
        AllowTcpForwarding no
        AllowAgentForwarding no
        AllowStreamLocalForwarding no
        PermitTunnel no
        PermitTTY no
        X11Forwarding no
    '';
  };
}
