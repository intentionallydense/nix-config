# t3code: the T3 Code server that the user's laptop and phone connect to.
#
# T3 Code installs and updates itself under ~/.t3/runtime/versions, so nix holds
# only the service, not the program. The service starts whichever version T3
# last switched to (service-state.json), so an update needs no rebuild.
#
# Update from the app. `t3 update` in a terminal also works, but replaces the
# link below with a service file of its own; the next rebuild puts it back.
#
# It listens on tin's tailnet address only. Signing in a device: `t3 pair`.
#
# A restart ends the turns of all agents running in T3 Code, so a rebuild never
# restarts it. After a change here: systemctl --user restart t3code
# It was a hand-made unit in ~/.config/systemd/user until 2026-12.
#
# Used by: tin.
{ lib, pkgs, username, ... }:
let
  home = "/home/${username}";
  base = "${home}/.t3";
  log = "append:${base}/userdata/logs/boot-service.log";
  launch = pkgs.writeShellScript "t3code-launch" ''
    versions=${base}/runtime/versions
    v=$(${pkgs.jq}/bin/jq -r '.activeVersion // empty' ${base}/runtime/service-state.json)
    if [ -z "$v" ] || [ ! -x "$versions/$v/t3" ]; then
      v=$(${pkgs.coreutils}/bin/ls "$versions" | ${pkgs.coreutils}/bin/sort -V | ${pkgs.coreutils}/bin/tail -n 1)
      echo "t3code: no usable active version in service-state.json, starting $v" >&2
    fi
    exec "$versions/$v/t3" __service-launcher
  '';
in
{
  systemd.user.services.t3code = {
    description = "T3 Code server";
    wantedBy = [ "default.target" ];
    restartIfChanged = false;
    stopIfChanged = false;
    unitConfig = {
      ConditionUser = username;
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    environment = {
      T3CODE_HOME = base;
      T3_BOOT_SERVICE_UNIT = "t3code.service";
      T3CODE_HOST = "100.65.236.26";
      T3CODE_PORT = "3773";
      # ~/.local/bin first: the claude and codex there update themselves
      PATH = lib.mkForce "${home}/.local/bin:/run/wrappers/bin:${home}/.nix-profile/bin:/nix/profile/bin:${home}/.local/state/nix/profile/bin:/etc/profiles/per-user/${username}/bin:/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin";
    };
    serviceConfig = {
      Type = "simple";
      WorkingDirectory = home;
      ExecStart = launch;
      KillMode = "mixed"; # T3 stops its agents itself
      Restart = "always";
      RestartSec = 5;
      OOMPolicy = "continue"; # one agent out of memory doesn't end the rest
      ManagedOOMPreference = "avoid";
      CPUWeight = 1000;
      IOWeight = 1000;
      StandardOutput = log;
      StandardError = log;
    };
  };

  # T3 Code looks for its service file here
  systemd.user.tmpfiles.users.${username}.rules = [
    "L+ ${home}/.config/systemd/user/t3code.service - - - - /etc/systemd/user/t3code.service"
  ];
}
