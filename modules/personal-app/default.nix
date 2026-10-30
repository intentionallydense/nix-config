# personal-app: backend for the "Tin" iPhone app (code in ~/personal-app).
#
# Serves the mini-apps in web/ and takes voice-note uploads, which it
# transcribes locally with whisper.cpp into voice-notes/YYYY-MM-DD/. Anything
# else devices send (reading list, later health data) goes under data/; saved
# articles are fetched and turned into markdown with trafilatura.
#
# Served at https://app.intentiondense.net, a tailnet-only vhost in
# modules/tailnet-https. There's no app login: the tailnet is the auth boundary,
# and uploads need a custom header that cross-site forms can't send.
#
# DNS: app A/AAAA -> tin's tailnet addresses (same as board./forecasts.).
#
# Used by: tin.
{ pkgs, username, ... }:
let
  dir = "/home/${username}/personal-app";
in
{
  # Must exist before the service starts: BindPaths is set up first.
  systemd.tmpfiles.rules = [
    "d ${dir}/voice-notes 0700 ${username} users -"
    "d ${dir}/data 0700 ${username} users -"
  ];

  # Lets the user (and agents working as them) deploy server/ changes with a
  # plain `systemctl restart personal-app`, no sudo. Restart only, this unit only.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "personal-app.service" &&
          action.lookup("verb") == "restart" &&
          subject.user == "${username}") {
        return polkit.Result.YES;
      }
    });
  '';

  systemd.services.personal-app = {
    description = "personal-app backend (voice notes, reading list, mini-apps)";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.ffmpeg-headless pkgs.whisper-cpp pkgs.python3Packages.trafilatura ];
    environment.PYTHONUNBUFFERED = "1";
    serviceConfig = {
      Type = "simple";
      User = username;
      ExecStart = "${pkgs.python3}/bin/python3 -I ${dir}/server/app.py --host 127.0.0.1 --port 8796";
      Restart = "on-failure";
      RestartSec = 10;
      # Transcription is CPU-heavy; let everything else go first.
      Nice = 10;
      MemoryMax = "4G";
      # /home is an empty tmpfs apart from the project (read-only) and the
      # directories the app writes: voice-notes/ and data/.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ "${dir}/voice-notes" "${dir}/data" ];
    } // import ../hardening.nix;
  };
}
