# reading-export: a read-only copy of the personal-app reading list in
# grokbot's share (/srv/grokbot/share/reading-list), refreshed hourly.
#
# grokbot gets no network access to app.intentiondense.net: everything there
# trusts the tailnet as its login (it could post to the board as the user,
# read voice notes and Health data). This copy carries only article metadata
# and extracted text; audio, source HTML and playback positions stay on tin.
#
# One-way: the job reads data/articles (read-only bind) and writes the share
# directory. Nothing on tin reads anything back from it.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  articles = "/home/${username}/personal-app/data/articles";
  outDir = "/srv/grokbot/share/reading-list";

  readme = pkgs.writeText "reading-list-README.md" ''
    # Reading list

    The articles the user has saved to read, copied from tin every hour.
    This is a read-only copy: changes here don't reach tin.

    - `reading-list.json`: `{"articles": [...]}`, newest first. Each has url,
      title, author, site, published, description, saved_at, words, minutes,
      `read` / `archived` (the user's own state), progress (0–1, how far they
      got), status (`done` once the text is extracted), and `text`: the path
      of the extracted markdown under `text/`, when there is one.
    - `text/<id>.md`: the article text as extracted on tin.
  '';

  script = pkgs.writers.writePython3 "reading-export"
    { flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./reading-export.py);
in
{
  systemd.tmpfiles.rules = [
    "d ${outDir} 2750 ${username} grokshare -" # grokbot reads, can't write
  ];

  systemd.services.reading-export = {
    description = "Copy the reading list into grokbot's share";
    serviceConfig = {
      Type = "oneshot";
      User = username;
      Group = "grokshare";
      UMask = "0027";
      ExecStart = "${script} ${articles} ${outDir} ${readme}";
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ articles ];
      ReadWritePaths = [ outDir ];
      PrivateNetwork = true;
    } // import ../hardening.nix // {
      RestrictAddressFamilies = [ "AF_UNIX" ];
    };
  };

  systemd.timers.reading-export = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };
}
