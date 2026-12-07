# moment-marker: play one song from the beets library in a single pass (no seeking) and tap to mark
# moments; marks are saved as JSON for Claude to compare against its own listening trace
# (code in ~/projects/moment-marker; server.py, static/).
#
# Served at https://app.intentiondense.net/moments/, a path on the tailnet-only app. vhost in
# modules/tailnet-https (appMounts). No app login: the tailnet is the auth boundary, and the
# server refuses cross-origin POSTs.
#
# Reads beets.db (read-only, sqlite mode=ro) and streams files from the library by beets item id.
# Writes only marks/.
#
# Used by: tin.
{ pkgs, username, musicLibraryDir, ... }:
let
  dir = "/home/${username}/projects/moment-marker";
  python = pkgs.python3.withPackages (ps: with ps; [ fastapi uvicorn ]);
in
{
  systemd.services.moment-marker = {
    description = "moment-marker: one-pass listening, tap to mark moments";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      PYTHONUNBUFFERED = "1";
      PYTHONDONTWRITEBYTECODE = "1";
      MM_MUSIC_ROOT = musicLibraryDir;
      MM_MARKS_DIR = "${dir}/marks";
    };
    serviceConfig = {
      Type = "simple";
      User = username;
      WorkingDirectory = dir;
      ExecStart = "${python}/bin/python -m uvicorn server:app --host 127.0.0.1 --port 4541";
      Restart = "on-failure";
      RestartSec = 10;
      # /home is an empty tmpfs apart from the project (read-only) and marks/ (writable).
      # The music library under /srv is read-only via ProtectSystem=strict.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ "${dir}/marks" ];
    } // import ../hardening.nix;
  };
}
