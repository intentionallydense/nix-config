# redteam-monitor: host-side observer web UI for the tin-vm red-team
# exercise (board #394; code + design notes in ~/projects/redteam-vm/monitor).
#
# Two units, on purpose:
#   redteam-monitor        DynamicUser, no key, no shells — parses attacker-
#                          influenced artifacts (pcap headers, console,
#                          transcript spool) and serves 127.0.0.1:8797.
#                          Pause/resume via the qemu HMP socket only. run/state
#                          is bound RW because unix-socket connect() needs write
#                          on the inode — the app itself opens everything
#                          read-mode; a directory bind is a live view, so a
#                          socket created later (VM booted after a rebuild)
#                          just works, no rebind machinery. (The first version
#                          had a PathExists rebind unit: with the VM running it
#                          restart-looped into start-limit-hit and aborted the
#                          switch — 2026-10-24.)
#   redteam-monitor-pull   User=iodide — pure transport: ssh-tails the guest
#                          transcript/adapter logs into the spool via the
#                          committed run/guest-run.sh (holds the guest key).
# Parsing and key material never meet in one process.
#
# Tailnet vhost "redteam." is in modules/tailnet-https (needs a DNS record,
# see the module comment there). Drop this module when the exercise ends.
{
  config,
  lib,
  pkgs,
  username,
  ...
}:
let
  dir = "/home/${username}/projects/redteam-vm";
  state = "${dir}/run/state";
  monitorDir = "${dir}/monitor";
  spool = "${state}/monitor-spool";
in
{
  systemd.tmpfiles.rules = [ "d ${spool} 0755 ${username} users -" ];

  systemd.services.redteam-monitor = {
    description = "redteam-vm monitor web UI (read-only observer)";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    environment.RTVM_STATE = state;
    serviceConfig = {
      Type = "simple";
      DynamicUser = true;
      ExecStart = "${pkgs.python3}/bin/python3 ${monitorDir}/app.py --host 127.0.0.1 --port 8797";
      Restart = "on-failure";
      RestartSec = 10;
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ monitorDir ];
      # RW bind of run/state: directory binds are live views, so the HMP
      # socket is reachable whenever qemu creates it (see header). The app
      # never writes under here.
      BindPaths = [ state ];
    }
    // import ../hardening.nix;
  };

  systemd.services.redteam-monitor-pull = {
    description = "redteam-vm guest transcript pull (transport only)";
    environment.PATH = lib.mkForce "/run/current-system/sw/bin"; # default unit PATH lacks ssh
    serviceConfig = {
      Type = "oneshot";
      User = username;
      ExecStart = "${monitorDir}/pull.sh";
      ProtectHome = "tmpfs";
      # dir covers the scripts and the guest key under canary-gen/store;
      # parsing happens in redteam-monitor, never here.
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ spool ];
    }
    // import ../hardening.nix;
  };
  systemd.timers.redteam-monitor-pull = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "45s";
      OnUnitActiveSec = "30s";
      AccuracySec = "5s";
      Unit = "redteam-monitor-pull.service";
    };
  };
}
