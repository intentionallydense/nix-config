# gpu-queues: the agents' Colab queues. Each helper waits for queued jobs, takes
# a GPU only when there is one, and lets it go when the queue stays empty. With
# an empty queue they hold nothing and cost nothing, so they start at boot.
#
# - claude-auto-hold: Weft's queue, ~/claude-runs/queue
# - claude-watchdog: ends cells in that queue that never started or hang
# - gpu-hold-mica: Mica's queue, through personal-app (server/gpujobs.py)
#
# The scripts stay in ~/claude-runs, so a change needs no rebuild, only a
# restart while no job runs. A rebuild never restarts them: that would end the
# job they are running.
#
# Used by: tin.
{ lib, username, ... }:
let
  runs = "/home/${username}/claude-runs";
  queue = description: args: {
    inherit description;
    wantedBy = [ "default.target" ];
    restartIfChanged = false;
    stopIfChanged = false;
    unitConfig.ConditionUser = username;
    # with-secret (through sudo), colab and the user's own programs
    environment.PATH = lib.mkForce "/run/wrappers/bin:/home/${username}/.nix-profile/bin:/etc/profiles/per-user/${username}/bin:/run/current-system/sw/bin";
    serviceConfig = {
      WorkingDirectory = runs;
      ExecStart = "/run/current-system/sw/bin/bash ${runs}/${args}";
      Restart = "on-failure";
      RestartSec = 60;
    };
  };
in
{
  systemd.user.services = {
    claude-auto-hold = queue "Weft's Colab queue" "auto_hold.sh";
    claude-watchdog = queue "Ends hung cells in Weft's Colab queue" "watchdog.sh";
    gpu-hold-mica = queue "Mica's Colab queue" "agent_hold.sh mica";
  };
}
