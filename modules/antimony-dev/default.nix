# antimony-dev: the dev server of the T3 Code fork (~/projects/antimony) as a
# user service, so it outlives the agent session or terminal that started it.
# Reached at https://antimony.intentiondense.net (modules/tailnet-https).
#
# Started on demand, not at boot (it holds about 5 GB while running):
#   systemctl --user start|stop|restart|status antimony-dev
#   journalctl --user -u antimony-dev -f
#
# NOT sandboxed, unlike the services that import modules/hardening.nix, and on
# purpose: like the stock T3 server (~/.config/systemd/user/t3code.service,
# written by T3 itself) its job is to run coding agents as iodide with
# iodide's files, tools and logins, so a filesystem or syscall sandbox would
# either break the agents or protect nothing. What it does have: loopback-only
# listeners (web 5733, backend 13773), the tailnet-only vhost in front, state
# of its own in ~/projects/antimony-state, and a memory ceiling.
#
# Used by: tin.
{ lib, ... }:
{
  systemd.user.services.antimony-dev = {
    description = "Antimony (T3 Code fork) dev server";
    unitConfig = {
      ConditionUser = "iodide";
      ConditionPathExists = "/home/iodide/projects/antimony/tin-dev";
    };
    # Agents started from this server need the same PATH as a login shell.
    environment.PATH = lib.mkForce "/home/iodide/.local/bin:/run/wrappers/bin:/etc/profiles/per-user/iodide/bin:/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin";
    serviceConfig = {
      Type = "simple";
      WorkingDirectory = "/home/iodide/projects/antimony";
      ExecStart = "/home/iodide/projects/antimony/tin-dev";
      Restart = "on-failure";
      RestartSec = 10;
      # tin has 15 GB. The bundler alone takes about 3 GB.
      MemoryHigh = "6G";
      MemoryMax = "8G";
    };
  };
}
