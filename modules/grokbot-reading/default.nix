# grokbot-reading: grokbot sees the personal-app reading list and adds its
# morning recommendations to it, through its share on tin. grokbot gets no
# network access to app.intentiondense.net: everything there trusts the tailnet
# as its login (it could post to the board as the user, read voice notes and
# Health data).
#
# Out (reading-export, hourly): /srv/grokbot/share/reading-list/, read-only
#   for grokbot. Metadata plus extracted text for the user's own saves; audio,
#   source HTML and playback positions stay on tin.
# In (reading-import, every 15 min): grokbot writes any number of *.json files
#   to /srv/grokbot/share/reading-suggestions/. The importer is a
#   DynamicUser that sees only that directory and may only connect to
#   tin itself. It takes https URLs plus a one-line note (no count limit: the
#   user vets each one) and POSTs them to personal-app's /api/suggestions. Nothing is fetched
#   then: the reading page's Suggested tab shows each URL as plain text, and
#   tin fetches a page only once the user taps Add (it then becomes an
#   ordinary article with via = "grokbot").
#
# Closing the loop: the export sends back nothing tin fetched for a grokbot
# suggestion (only its URL, note and the user's read state). Otherwise a
# suggested URL that redirects or rebinds into tin's own network could get
# tin to fetch something and hand it to grokbot.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  articles = "/var/lib/personal-app/data/articles";
  suggestions = "/var/lib/personal-app/data/suggestions";
  share = "/srv/grokbot/share";
  outDir = "${share}/reading-list";
  inDir = "${share}/reading-suggestions";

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
    - Suggestions of yours the user added show up with `"via": "grokbot"` and
      only url, note, saved_at and the user's read/archived/progress state.
      You chose them, so fetch them yourself if you need the text.
    - `suggestions.json`: every suggestion of yours tin has received, with
      status `pending` (not looked at yet), `added` or `dismissed`, and when.

    ## Adding to the list

    Write any number of `.json` files into `../reading-suggestions/`
    (names: letters, digits, `.`, `_`, `-`; e.g. `2026-11-04.json`), each
    up to 1 MB:

        {"articles": [{"url": "https://…", "why": "one line on why"}]}

    https only, host names in plain ASCII, `why` up to 300 characters of
    plain text; other fields are ignored, and entries that don't fit are
    skipped one by one. tin checks every 15 minutes, skips files changed in
    the last two minutes (so write each in one go), and reads a file again
    whenever its content changes. Sending a link twice does nothing.

    The user sees each URL as text with your `why`, and adds or dismisses
    it; tin only fetches the ones added. A dismissed link stays dismissed if
    you suggest it again. `suggestions.json` here shows what became of each.
  '';

  exportScript = pkgs.writers.writePython3 "reading-export"
    { flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./reading-export.py);
  importScript = pkgs.writers.writePython3 "reading-import"
    { flakeIgnore = [ "E501" ]; }
    (builtins.readFile ./reading-import.py);
in
{
  systemd.tmpfiles.rules = [
    "d ${outDir} 2750 personal-app grokshare -" # grokbot reads, can't write
    "Z ${outDir} - personal-app grokshare -" # was the user's until 2026-12
    "d ${inDir} 2770 grokbot grokshare -" # grokbot writes
  ];

  systemd.services.reading-export = {
    description = "Copy the reading list into grokbot's share";
    after = [ "personal-app-setup.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "personal-app"; # the articles are in the app's own folder
      Group = "grokshare";
      UMask = "0027";
      ExecStart = "${exportScript} ${articles} ${suggestions}/suggestions.json ${outDir} ${readme}";
      ProtectHome = true;
      # Of the app's folder, only these two.
      TemporaryFileSystem = "/var/lib/personal-app:ro,mode=0755";
      BindReadOnlyPaths = [ articles "-${suggestions}" ]; # suggestions/ appears on first use
      ReadWritePaths = [ outDir ];
      PrivateNetwork = true;
    } // import ../hardening.nix // {
      RestrictAddressFamilies = [ "AF_UNIX" ];
    };
  };

  systemd.services.reading-import = {
    description = "Add grokbot's reading suggestions to the reading list";
    after = [ "personal-app.service" ];
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      SupplementaryGroups = [ "grokshare" ];
      StateDirectory = "reading-import";
      ExecStart = "${importScript} ${inDir} /var/lib/reading-import https://app.intentiondense.net/api/suggestions";
      ProtectHome = true;
      # Only the suggestions directory, read-only; the rest of /srv is hidden.
      TemporaryFileSystem = "/srv";
      BindReadOnlyPaths = [ inDir ];
      IPAddressDeny = "any";
      IPAddressAllow = [ "localhost" "100.65.236.26" "fd7a:115c:a1e0::635:ec1b" ]; # the resolver, and nginx under tin's tailnet addresses
      MemoryMax = "256M";
      TimeoutStartSec = 300; # a oneshot's run time is its start time
    } // import ../hardening.nix // {
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
      UMask = "0077";
    };
  };

  systemd.timers.reading-export = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };

  systemd.timers.reading-import = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/15";
      Persistent = true;
    };
  };
}
