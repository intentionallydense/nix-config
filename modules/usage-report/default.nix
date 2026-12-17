# usage-report: every 10 minutes, tin's own Claude Code token counts for the
# Usage tile in personal-app, plus an alert when another machine's reporter has
# gone quiet. (mica and weft report theirs over the app's API.)
#
# The script lives in ~/personal-app/tools (the user's copy of the app's code)
# and is used as it is there: no rebuild for a change to it. A user service,
# because it reads ~/.claude. It was a hand-made unit in ~/.config/systemd/user
# until 2026-12.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  app = "/home/${username}/personal-app";
  tray = "/srv/app-tray"; # modules/personal-app
in
{
  systemd.user.services.usage-report = {
    description = "Usage tile: tin's Claude Code token counts + watch other reporters";
    unitConfig.ConditionUser = username;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${app}/tools/usage-report.py --source claude --reporter tin --alert --watch-dir ${tray}/usage --out ${tray}/usage/tin.json";
    };
    path = [
      "/run/wrappers"
      "/run/current-system/sw"
    ]; # what the hand-made unit had
  };
  systemd.user.timers.usage-report = {
    description = "Usage reporter every 10 min";
    unitConfig.ConditionUser = username;
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "10min";
    };
  };
}
