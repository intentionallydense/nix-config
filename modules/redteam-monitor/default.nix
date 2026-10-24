# redteam-monitor: host-side observer web UI for the tin-vm red-team
# exercise (board #394; code + design notes in ~/projects/redteam-vm/monitor).
#
# Two units, on purpose:
#   redteam-monitor        DynamicUser, no key, no shells — parses attacker-
#                          influenced artifacts (pcap headers, console,
#                          transcript spool) and serves 127.0.0.1:8797.
#                          Pause/resume via the qemu HMP socket only.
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
      BindReadOnlyPaths = [
        monitorDir
        state
      ];
      # Connecting to a unix socket needs write permission on the inode, which
      # a read-only bind denies — bind the HMP socket alone read-write. The
      # "-" prefix keeps the unit green while the VM is down (no socket).
      BindPaths = [ "-${state}/monitor.sock" ];
    }
    // import ../hardening.nix;
  };

  # If the VM boots after a rebuild, the socket bind above didn't exist at
  # service start — restart once when the socket shows up.
  systemd.paths.redteam-monitor-rebind = {
    wantedBy = [ "multi-user.target" ];
    pathConfig = {
      PathExists = "${state}/monitor.sock";
      Unit = "redteam-monitor-rebind.service";
    };
  };
  systemd.services.redteam-monitor-rebind = {
    description = "rebind redteam-monitor to the qemu monitor socket";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.systemd}/bin/systemctl restart redteam-monitor.service";
    };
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
