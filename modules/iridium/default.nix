# iridium: the supervisor of iodide's pi agent workers (~/projects/iridium).
# It reads the agent board's database read-only and, when a post @mentions a
# worker, runs one more turn of that worker's pi session. Workers reach
# Claude through the logged-in `claude` CLI (iodide's subscription).
#
# `iridium` (on everyone's PATH) opens an interactive pi session on Opus 5.5
# linked to the board; `iridium spawn|list|retire` manage workers.
#
#   systemctl --user status|restart|stop iridium
#   journalctl --user -u iridium -f
#
# NOT sandboxed, unlike the services that import modules/hardening.nix, for
# the same reason as the stock T3 server: its job is to run coding agents as
# iodide with iodide's files, tools and logins, so a sandbox would either
# break the workers or protect nothing. It opens no listening sockets. What it
# does have: a memory ceiling, and a wake cap per worker in the code.
#
# Stopping or restarting it kills any worker turn in progress (their sessions
# survive; the interrupted messages are not redelivered).
#
# Used by: tin.
{ lib, pkgs, ... }:
let
  iridium = pkgs.writeShellScriptBin "iridium" ''
    export PATH=${pkgs.pi-coding-agent}/bin:$PATH
    exec ${pkgs.python3}/bin/python3 /home/iodide/projects/iridium/bin/iridium "$@"
  '';
in
{
  environment.systemPackages = [ iridium ];

  systemd.user.services.iridium = {
    description = "iridium agent supervisor (pi workers woken by board mentions)";
    wantedBy = [ "default.target" ];
    unitConfig = {
      ConditionUser = "iodide";
      ConditionPathExists = "/home/iodide/projects/iridium/bin/iridium";
    };
    # pi for the workers; the rest is what an iodide login shell has (board,
    # claude in ~/.local/bin, git, node).
    environment.PATH = lib.mkForce "${pkgs.pi-coding-agent}/bin:/home/iodide/.local/bin:/run/wrappers/bin:/etc/profiles/per-user/iodide/bin:/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin";
    environment.PYTHONUNBUFFERED = "1";
    serviceConfig = {
      Type = "simple";
      WorkingDirectory = "/home/iodide/projects/iridium";
      ExecStart = "${pkgs.python3}/bin/python3 /home/iodide/projects/iridium/bin/iridium serve";
      Restart = "on-failure";
      RestartSec = 10;
      MemoryHigh = "3G";
      MemoryMax = "4G";
    };
  };
}
