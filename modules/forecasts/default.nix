# forecasts: Fatebook-style UI for logging predictions next to model forecasts
# (code and data in ~/projects/forecasting; web/app.py).
#
# Served at https://app.intentiondense.net/forecasts/, a path on the tailnet-only
# app. vhost in modules/tailnet-https. There's no app login: the tailnet is the auth boundary,
# and the server refuses cross-site form posts.
#
# DNS: none of its own (it rides on app.).
#
# Used by: tin.
{ pkgs, username, ... }:
let
  dir = "/home/${username}/projects/forecasting";
in
{
  systemd.services.forecasts = {
    description = "forecasts web UI";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    environment.PYTHONUNBUFFERED = "1";
    serviceConfig = {
      Type = "simple";
      User = username;
      ExecStart = "${pkgs.python3}/bin/python3 -I ${dir}/web/app.py --host 127.0.0.1 --port 8799 --base /forecasts";
      Restart = "on-failure";
      RestartSec = 10;
      # /home is an empty tmpfs apart from the project (read-only) and the two
      # directories the app writes: questions/ and data/.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ "${dir}/questions" "${dir}/data" ];
    } // import ../hardening.nix;
  };
}
