# Navidrome streaming, slskd acquisition, music-shelf search and beets import.
# The laptop docks the MP3 player; echo-selection still uses mp3-sync as a
# library and reads the user-owned mp3-sync-env template below.
{ pkgs, config, username, musicLibraryDir, ... }:
let
  musicDir = musicLibraryDir;

  # The timer-reachable import scripts run from the read-only Nix store, not
  # from the iodide-writable ${musicDir}/scripts (red-team run 1, H3): with the
  # ExecStart under /srv, anything that could write there — a compromised agent
  # running as iodide — got scheduled execution every 15 min with the import
  # unit's injected service secrets in its environment. music-import calls two
  # siblings (music-import-sweep, star-new-albums) via SCRIPTS_DIR, so all three
  # must live in the store or the move is pointless; SCRIPTS_DIR is patched to
  # point at the bundle. These are also on iodide's PATH (systemPackages below)
  # so manual runs use the same store copies. The other ~8 scripts in that dir
  # (aotd-*, mp3-sync, echo-selection, …) are manual/laptop tools no systemd
  # timer reaches, and stay live-editable in ${musicDir}/scripts.
  musicScripts = pkgs.runCommandLocal "music-import-scripts" { } ''
    mkdir -p $out/bin
    cp ${./scripts/music-import}       $out/bin/music-import
    cp ${./scripts/music-import-sweep} $out/bin/music-import-sweep
    cp ${./scripts/star-new-albums}    $out/bin/star-new-albums
    chmod +x $out/bin/*
    substituteInPlace $out/bin/music-import \
      --replace 'SCRIPTS_DIR="$HOME/music_library/scripts"' "SCRIPTS_DIR=\"$out/bin\""
  '';

  # Python environment for music-shelf
  musicPython = pkgs.python3.withPackages (ps: with ps; [
    fastapi
    uvicorn
  ]);
in
{
  # --- Navidrome: music streaming server (Subsonic API) ---
  # Web UI and Subsonic API at https://music.intentiondense.net (nginx →
  # 127.0.0.1:4533, modules/tailnet-https); point Amperfy/Symfonium/DSub there.
  # Last.fm scrobbling: enable in Navidrome web UI > user settings > link Last.fm account.
  # The server-side API key is set below; per-user linking happens in the UI.
  services.navidrome = {
    enable = true;
    openFirewall = false;
    settings = {
      Address = "127.0.0.1"; # reached via nginx only, see tailnet-https
      Port = 4533;
      MusicFolder = "${musicDir}/library";
      DataFolder = "/var/lib/navidrome";
      ScanSchedule = "@every 5m";
      # Last.fm scrobbling. The API key + shared secret (from
      # https://www.last.fm/api/account/create) arrive as ND_LASTFM_APIKEY /
      # ND_LASTFM_SECRET via the navidrome-env sops template below. After a
      # rebuild, link the account in the web UI: Personal → Scrobble to Last.fm.
      LastFM.Enabled = true;
      # Don't split a single album folder into multiple "release" records based
      # on differing per-track metadata (e.g. some tracks with MusicBrainz IDs,
      # others without; mixed encoder TXXX leftovers from format conversion).
      # Group strictly by (album, albumartist). Cost: multi-disc box sets won't
      # be visually grouped — fine for this library, which is mostly mp3 albums.
      Scanner.GroupAlbumReleases = false;
      # When files disappear (dedupe, re-tag renames, deletions), Navidrome
      # only flags their entries "missing" — they linger as ghost/empty albums
      # forever (default PurgeMissing = "never"). "full" purges them on every
      # FULL scan (admin UI → Full Scan), keeping quick 5-min scans harmless:
      # a transiently unreadable library can't wipe play counts/ratings.
      Scanner.PurgeMissing = "full";
      # No plugins here. Since nixpkgs 2026-10-24 the wrapped package has no
      # share/plugins without any, and with plugins on (the module default)
      # Navidrome dies trying to mkdir the read-only Plugins.Folder there.
      Plugins.Enabled = false;
    };
  };
  # Navidrome and slskd need to read/write the music library
  users.users.navidrome.extraGroups = [ "media" ];
  users.users.slskd.extraGroups = [ "media" ];

  # slskd's default umask (022) makes downloaded files 0644 / dirs 0755 — group
  # `media` gets no write bit, so the music-import job (runs as the library owner,
  # also in `media`) can't clean up or delete files slskd created. The setgid bit
  # on the library dir already forces group=media; UMask=0002 completes the picture
  # by making slskd's output group-writable (files 0664, dirs 0775), so the import
  # pipeline can convert/prune/move freely. NOTE: only affects files slskd creates
  # *after* this is deployed; pre-existing download dirs keep their old perms.
  systemd.services.slskd.serviceConfig = {
    UMask = "0002";
    # slskd parses data from arbitrary Soulseek peers, so it is the likeliest
    # service to meet a hostile input. Close what the upstream module leaves
    # open (systemd-analyze security: 5.1). No MemoryDenyWriteExecute: .NET JITs.
    CapabilityBoundingSet = "";
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" "~@privileged" ];
    RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" "AF_NETLINK" ];
    RestrictRealtime = true;
    ProcSubset = "pid";
  };

  systemd.tmpfiles.rules = [
    "d ${musicDir} 3775 ${username} media -" # +t: media services can't rename scripts/ or music-shelf/ away
  ];

  # healthchecks ping URL for the music-auto-import dead-man check (root-read
  # by a `+`-prefixed ExecStartPost below).
  sops.secrets.hc_music_import_url = {
    owner = "root";
    mode = "0400";
  };

  # --- sops templates: compose secrets into env files for services ---
  sops.secrets.lastfm_api_key = { };
  sops.secrets.lastfm_secret = { };
  sops.templates."navidrome-env".content = ''
    ND_LASTFM_APIKEY=${config.sops.placeholder.lastfm_api_key}
    ND_LASTFM_SECRET=${config.sops.placeholder.lastfm_secret}
  '';
  systemd.services.navidrome.serviceConfig.EnvironmentFile =
    config.sops.templates."navidrome-env".path;

  sops.templates."slskd-env".content = ''
    SLSKD_SLSK_USERNAME=${config.sops.placeholder.slskd_slsk_username}
    SLSKD_SLSK_PASSWORD=${config.sops.placeholder.slskd_slsk_password}
    SLSKD_API_KEY=${config.sops.placeholder.slskd_api_key}
    SLSKD_USERNAME=${config.sops.placeholder.slskd_web_username}
    SLSKD_PASSWORD=${config.sops.placeholder.slskd_web_password}
  '';
  sops.templates."music-shelf-env".content = ''
    NAVIDROME_URL=http://localhost:4533
    NAVIDROME_USER=${config.sops.placeholder.navidrome_user}
    NAVIDROME_PASS=${config.sops.placeholder.navidrome_pass}
    SLSKD_URL=http://localhost:5030
    SLSKD_API_KEY=${config.sops.placeholder.slskd_api_key}
  '';
  sops.templates."mp3-sync-env" = {
    content = ''
      NAVIDROME_URL=http://localhost:4533
      NAVIDROME_USER=${config.sops.placeholder.navidrome_user}
      NAVIDROME_PASS=${config.sops.placeholder.navidrome_pass}
    '';
    owner = username;  # echo-selection runs over SSH as this user
  };

  # --- slskd: headless Soulseek client ---
  # Web UI at :5030, downloads to incoming/, shares library/ back to the network.
  # Credentials managed by sops-nix (see sops.templates above).
  services.slskd = {
    enable = true;
    # The web UI is tailnet-only; Soulseek goes through AirVPN (modules/vpn-namespace).
    openFirewall = false;
    domain = null; # No nginx reverse proxy — accessed directly over Tailscale
    environmentFile = config.sops.templates."slskd-env".path;
    settings = {
      directories = {
        downloads = "${musicDir}/incoming";
        incomplete = "${musicDir}/incoming/.incomplete";
      };
      shares = {
        directories = [ "${musicDir}/library" ];
      };
    };
  };

  # --- Packages: beets + audio tools ---
  # All beets plugins are enabled by default in nixpkgs; config.yaml controls which ones activate.
  environment.systemPackages = [
    pkgs.beets
    pkgs.ffmpeg
    pkgs.chromaprint  # AcoustID fingerprinting (fpcalc)
    musicPython
    musicScripts  # music-import + sweep + star-new-albums on PATH for manual runs
  ];

  # --- music-shelf: unified search web UI ---
  # Single search bar for library (Navidrome) + Soulseek (slskd).
  # One-click download from Soulseek, auto-import handles the rest.
  systemd.services.music-shelf = {
    description = "music-shelf — unified library + Soulseek search";
    after = [ "network.target" "navidrome.service" "slskd.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      User = username;
      WorkingDirectory = "${musicDir}/music-shelf";
      ExecStart = "${musicPython}/bin/python -m uvicorn server:app --host 127.0.0.1 --port 4534";
      Restart = "on-failure";
      RestartSec = 5;
      # Credentials managed by sops-nix (see sops.templates above)
      EnvironmentFile = config.sops.templates."music-shelf-env".path;
      # Read-only everywhere; it only calls the navidrome/slskd APIs and reads
      # import.log. No /home at all.
      ProtectHome = true;
    } // import ../hardening.nix;
  };

  # --- Auto-import: polls incoming/ every 15 minutes ---
  # Runs music-import when new downloads land. Handles the convert → quality gate → beet import pipeline.
  # EnvironmentFile=mp3-sync-env gives music-import the NAVIDROME_URL/USER/PASS
  # it needs to auto-star freshly-imported albums via star-new-albums.
  systemd.services.music-auto-import = {
    description = "Auto-import music from incoming/ to library/";
    serviceConfig = {
      Type = "oneshot";
      User = username;
      ExecStart = "${musicScripts}/bin/music-import";
      ExecStartPost = [
        # healthchecks dead-man ping — only fires on a successful run (oneshot
        # ExecStartPost semantics), so grace expiry catches both a failing
        # importer and a timer that silently stopped firing (how AOTD died).
        # `+` prefix: root, to read the 0400 ping-URL secret.
        "+${pkgs.writeShellScript "music-import-hc-ping" ''
          ${pkgs.curl}/bin/curl -fsS -m 10 \
            "$(cat ${config.sops.secrets.hc_music_import_url.path})" >/dev/null || true
        ''}"
      ];
      Environment = [
        "HOME=/home/${username}"
        "PATH=/run/current-system/sw/bin"
      ];
      # mp3-sync-env: Navidrome creds for the star-new-albums step.
      # slskd-env: SLSKD_API_KEY for the per-album import gate — music-import
      #   asks slskd which incoming/ dirs still have active transfers and
      #   imports only quiescent albums, instead of the old global-mtime gate
      #   that let one live download starve every finished album (2026-07-03).
      EnvironmentFile = [
        config.sops.templates."mp3-sync-env".path
        config.sops.templates."slskd-env".path
      ];
    };
  };
  systemd.timers.music-auto-import = {
    description = "Run music-import every 15 minutes";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* *:00,15,30,45:00";
      Persistent = true;
    };
  };

  # Navidrome (4533) and music-shelf (4534) bind 127.0.0.1 and are reached
  # through nginx at music.intentiondense.net and app.intentiondense.net/shelf/ (tailnet-only, see
  # modules/tailnet-https), so they stay unreachable even if the firewall changes.
  # (They bound 0.0.0.0 behind trustedInterfaces until 2026-11-03.)

}
