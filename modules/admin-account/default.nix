# admin-account: root goes through a separate login, not the agents' account.
#
# Everything agents run (Claude, T3, uv/npm packages, VS Code server) runs as
# ${username}, which can rewrite its own shell config and PATH. If that account
# could sudo, compromised code there could plant a fake `sudo` and capture the
# password. So sudo belongs to `adminUser`, reached only by ssh from the
# laptop over the tailnet (port 22 is closed publicly), and never by
# `su`/`sudo -u` from a ${username} terminal.
#
# Rolled out 2026-10-24: the account and its password first, tested from
# germanium, then ${username} left wheel. Keep that order if this ever moves.
#
# Rebuild from here:
#   sudo nixos-rebuild switch --flake /home/${username}/nix-config#tin
# (root can read the checkout; review `git diff` first, since ${username}
# can write to it).
#
# Used by: tin.
{ pkgs, username, ... }:
let
  adminUser = "sylvia";
in
{
  users.users.${adminUser} = {
    isNormalUser = true;
    homeMode = "0700";
    extraGroups = [ "wheel" ];
    shell = pkgs.fish;
    # The laptop only. Password (for sudo) is set imperatively with passwd;
    # users.mutableUsers is on, so it persists across rebuilds.
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEYGcVBpRE3t9VVEq8Mbq7wtf7YkbG4PaTYGzLSayPdk sylvia@germanium"
    ];
  };
}
