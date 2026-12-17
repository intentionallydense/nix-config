# personal-app: backend for the "Stannum" iPhone app.
#
# Serves the mini-apps in web/ and takes voice-note uploads, which it
# transcribes locally with whisper.cpp into voice-notes/YYYY-MM-DD/. Anything
# else devices send (reading list, Apple Health, jet-lag trips) goes under
# data/. Saved articles are turned into markdown with trafilatura, then read
# aloud with Kokoro (personal-app-tts; model in models/kokoro, fetched by
# server/fetch-tts.sh).
#
# Camera mini-app: the Mac uploads blog-ready photos from the camera card;
# posting queues a job in the tray's camera/outbox/, and personal-app-blog-publish
# (below, a path unit that fires when outbox/ is non-empty) commits it to the
# website repo and pushes. That runs as the user, outside the web service's
# sandbox, so only it ever holds the GitHub credentials (gh's git helper in
# ~/.gitconfig); the login-less web service can only queue posts.
#
# Served at https://app.intentiondense.net, a tailnet-only vhost in
# modules/tailnet-https. There's no app login: the tailnet is the auth boundary,
# and uploads need a custom header that cross-site forms can't send.
#
# DNS: app A/AAAA -> tin's tailnet addresses (same as photos./music./books.).
# Also hosts /board/, /forecasts/ and /shelf/ (appMounts in modules/tailnet-https).
#
# Who can reach what (since 2026-12; before, everything ran as the user):
#   /var/lib/personal-app       the app's own data (health, ask, letters, voice
#                               notes, models). 0700: only the app's user.
#   /srv/app-tray               what the app shares with the user's own helpers:
#                               drop/, usage/, gpu/queue/, camera/, signin/. Default ACLs give
#                               both sides access. Nothing private belongs here.
#   /var/lib/personal-app-code  the code, owned by a third user. The app can read
#                               it and not change it.
#   /run/personal-app.sock      nginx only. There's no TCP port, and nginx turns
#                               away tin's own addresses (modules/tailnet-https),
#                               so programs on tin can't ask the app either.
#
# Updates: the agents that maintain the app push over SSH with a key that can do
# nothing else (git push, restart, status). The push is compiled, put in place
# and restarted; if the app doesn't come up, the last version goes back. Whoever
# holds such a key controls the code and so, in the end, the data it reads.
#
# Used by: tin.
{ config, lib, pkgs, username, ... }:
let
  state = "/var/lib/personal-app";
  tray = "/srv/app-tray";
  code = "/var/lib/personal-app-code";
  current = "${code}/current";
  socket = "/run/personal-app.sock";
  home = "/home/${username}/personal-app"; # the user's own copy of the code; until 2026-12 the app ran from here

  ttsPython = pkgs.python3.withPackages (ps: [ ps.kokoro ps.soundfile ps.spacy-models.en_core_web_sm ]);
  # Kokoro + PyTorch live here rather than in the service's own python, which
  # stays stdlib-only. torch wants a writable cache dir; PrivateTmp gives one.
  tts = pkgs.writeShellScriptBin "personal-app-tts" ''
    export XDG_CACHE_HOME=/tmp/cache PERSONAL_APP_TTS_MODELS=${state}/models/kokoro
    exec ${ttsPython}/bin/python3 -I ${current}/server/tts.py "$@"
  '';
  # Push notifications (server/push.py): APNs needs HTTP/2 and ES256 JWTs, which
  # the stdlib can't do, so sends go through this helper's own python.
  apnsPython = pkgs.python3.withPackages (ps: [ ps.httpx ps.h2 ps.pyjwt ps.cryptography ]);
  apns = pkgs.writeShellScriptBin "personal-app-apns" ''
    exec ${apnsPython}/bin/python3 -I ${current}/server/apns_send.py "$@"
  '';

  # Puts a commit in place: its files in releases/<rev>, `current` pointing there,
  # the app restarted. Runs as personal-app-deploy.
  release = pkgs.writeShellApplication {
    name = "personal-app-release";
    runtimeInputs = [ pkgs.git pkgs.coreutils pkgs.gnutar pkgs.findutils pkgs.util-linux pkgs.python3 config.systemd.package ];
    text = ''
      rev=$1
      cd ${code}
      exec 9>lock; flock 9
      new=releases/$rev
      if [ ! -d "$new" ]; then
        rm -rf "$new.part"; mkdir -p "$new.part"
        git --git-dir=repo.git archive "$rev" | tar x -C "$new.part"
        python3 -I - "$new.part"/server/*.py <<'PY'
      import sys
      for f in sys.argv[1:]:
          compile(open(f, encoding="utf-8").read(), f, "exec")
      PY
        mv -T "$new.part" "$new"
      fi
      old=$(readlink current || true)
      point() { ln -sfn "$1" current.new; mv -T current.new current; }
      up() {
        systemctl restart personal-app.service || return 1
        sleep 6
        systemctl is-active -q personal-app.service && [ "$(systemctl show -p NRestarts --value personal-app.service)" = 0 ]
      }
      point "$new"
      if up; then
        echo "live: $rev"
        find releases -mindepth 1 -maxdepth 1 -printf '%T@ %p\n' | sort -rn | tail -n +6 | cut -d' ' -f2- \
          | while read -r d; do [ "$d" = "$(readlink current)" ] || [ "$d" = "$old" ] || rm -rf "$d"; done
      elif [ -n "$old" ] && [ "$old" != "$new" ]; then
        point "$old"
        systemctl restart personal-app.service || true
        echo "the app did not come up with $rev; back on ''${old#releases/}"
        exit 1
      else
        echo "the app did not come up with $rev"
        exit 1
      fi
    '';
  };
  # Outside the repo, so a push can't change them.
  hooks = pkgs.runCommandLocal "personal-app-hooks" { } ''
    mkdir $out
    cat > $out/post-receive <<'SH'
    #!${pkgs.runtimeShell}
    while read -r _ new ref; do
      case $ref in
        refs/heads/master) case $new in *[!0]*) ${release}/bin/personal-app-release "$new" ;; esac ;;
        *) echo "$ref stored; only master goes live" ;;
      esac
    done
    SH
    chmod +x $out/post-receive
  '';
  # The only thing the deploy keys can run.
  deploy = pkgs.writeShellApplication {
    name = "personal-app-deploy";
    runtimeInputs = [ pkgs.git pkgs.coreutils config.systemd.package ];
    text = ''
      case ''${SSH_ORIGINAL_COMMAND:-} in
        "git-receive-pack '"*) exec git -c core.hooksPath=${hooks} -c receive.denyDeletes=true -c receive.denyNonFastForwards=true receive-pack ${code}/repo.git ;;
        "git-upload-pack '"*) exec git upload-pack ${code}/repo.git ;;
        restart) systemctl restart personal-app.service ;;
        status) readlink ${current}; systemctl show personal-app.service -p ActiveState -p ActiveEnterTimestamp -p NRestarts ;;
        *) echo "this key can: git push, git fetch, restart, status" >&2; exit 2 ;;
      esac
    '';
  };

  # Ask's sign-in to T3 Code lasts 30 days, and T3 gives no way to extend one. So
  # every ten days the user's side makes a code (good once, for 5 minutes) and
  # leaves it in the tray; the app's side signs in with it; then the user's side
  # ends the sign-ins before. The app never sees T3's files, the user never sees
  # the app's sign-in.
  signinUser = pkgs.writers.writePython3Bin "personal-app-signin-code" { flakeIgnore = [ "E501" ]; } ''
    import json
    import os
    import subprocess
    import time
    from pathlib import Path

    home = Path.home() / ".t3"
    version = json.loads((home / "userdata/server-runtime.json").read_text())["serverVersion"]
    t3 = str(home / "runtime/versions" / version / "t3")
    label = "Tin Ask (personal-app) "  # server/ask.py


    def auth(*args):
        out = subprocess.run([t3, "auth", *args], check=True, capture_output=True, text=True, timeout=60).stdout
        return json.loads(out) if "--json" in args else None


    def signins():
        return sorted((s for s in auth("session", "list", "--json") if ((s.get("client") or {}).get("label") or "").startswith(label)),
                      key=lambda s: s["issuedAt"])


    before = {s["sessionId"] for s in signins()}
    code = auth("pairing", "create", "--scope", "orchestration:read", "--scope", "orchestration:operate",
                "--ttl", "5m", "--label", "Tin Ask sign-in code", "--json")["credential"]
    box = Path("${tray}/signin")
    part = box / f".{os.getpid()}"
    part.write_text(code)
    part.rename(box / "code")
    for _ in range(60):
        time.sleep(3)
        new = [s for s in signins() if s["sessionId"] not in before]
        # written only once the app has tried the new one (ask.py checks it, then replaces the old)
        if new and (box / "ok").exists():
            break
    else:
        (box / "code").unlink(missing_ok=True)
        raise SystemExit("the app did not sign in; the sign-in from before still stands")
    (box / "ok").unlink()
    for s in before:
        auth("session", "revoke", s)
    print(f"signed in until {new[-1]['expiresAt']}; ended {len(before)} from before")
  '';
  signinApp = pkgs.writeShellApplication {
    name = "personal-app-signin";
    runtimeInputs = [ pkgs.coreutils pkgs.python3 ];
    text = ''
      cd ${tray}/signin
      rm -f ok
      c=$(cat code); rm -f code
      # the code is worth nothing after this, so it may be seen in the process list
      python3 -I ${current}/server/ask.py signin --data ${state}/data --code "$c"
      touch ok
    '';
  };

  # Runs once, before the first start: makes the folders and copies the data out of
  # the user's home. The old folder stays as it was, which is also the way back.
  # Only once, because it is root: later on the user can write in the tray, and
  # root must not follow what it finds there.
  setup = pkgs.writeShellApplication {
    name = "personal-app-setup";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.git pkgs.acl pkgs.util-linux ];
    text = ''
      [ ! -e ${state}/.ready ] || exit 0

      if [ ! -d ${home}/data ] || [ ! -d ${home}/server ]; then
        echo "nothing to start from: ${home} has no data/ and server/ (after a loss, restore them there first)" >&2
        exit 1
      fi

      rm -rf ${state}/data ${state}/voice-notes ${state}/models
      mkdir -p ${state}/data
      cp -a ${home}/data/. ${state}/data/
      for d in voice-notes models; do
        [ ! -d ${home}/$d ] || cp -a ${home}/$d ${state}/$d
        mkdir -p ${state}/$d
      done
      # The key comes from sops now.
      rm -f ${state}/data/push/AuthKey.p8
      mkdir -p ${tray}/gpu
      for d in drop usage camera gpu/queue; do
        rm -rf "${tray:?}/$d"
        if [ -d ${state}/data/$d ]; then mv ${state}/data/$d ${tray}/$d; else mkdir ${tray}/$d; fi
      done
      rm -rf ${tray}/camera/website # the publisher has its own clone
      mkdir -p ${tray}/camera/{outbox,jobs,photos} ${tray}/signin
      chown -hR personal-app:personal-app ${state} ${tray}
      # Both sides may read and write everything below, whoever made it. The top
      # folder comes last: until then the user can't get in and swap anything.
      for d in drop usage camera gpu signin; do
        setfacl -R -P -m "u:${username}:rwX,u:personal-app:rwX" ${tray}/$d
        find ${tray}/$d -type d -exec setfacl -m "d:u:${username}:rwX,d:u:personal-app:rwX" {} +
      done

      if [ ! -e ${code}/repo.git ]; then
        setpriv --reuid=personal-app-deploy --regid=personal-app-deploy --clear-groups \
          env HOME=${code} git init -q --bare -b master ${code}/repo.git
      fi
      if [ ! -e ${current} ]; then # what is in the user's folder, so the app runs before the first push
        mkdir -p ${code}/releases/first
        for d in server web; do [ ! -d ${home}/$d ] || cp -rP ${home}/$d ${code}/releases/first/; done
        ln -sfn releases/first ${current}
        chown -hR personal-app-deploy:personal-app-deploy ${code}/releases ${current}
      fi

      touch ${state}/.ready
      setfacl -m "u:${username}:x" ${tray}
    '';
  };
in
{
  options.personal-app.deployKeys = lib.mkOption {
    description = "Who may put new versions live: an SSH key, and the only address it works from.";
    type = lib.types.listOf (lib.types.submodule {
      options = {
        key = lib.mkOption { type = lib.types.str; };
        from = lib.mkOption { type = lib.types.str; };
      };
    });
  };

  config = {
    personal-app.deployKeys = [
      { from = "100.117.80.38"; key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICtSfKHf+EXSLwSCv5+GBqf6p2V5JNsxqiBcV8bjgvFz weft"; }
      { from = "100.119.160.7"; key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIRR6pkifuW8I7bPI6+igczhUxyLLurQuK7vZkeBl2OZ mica"; }
    ];

    users.users.personal-app = {
      isSystemUser = true;
      group = "personal-app";
      home = state;
    };
    users.groups.personal-app = { };
    users.users.personal-app-deploy = {
      isSystemUser = true;
      group = "personal-app-deploy";
      home = code;
      shell = pkgs.bashInteractive; # sshd runs the forced command through it
      openssh.authorizedKeys.keys = map (
        k: ''from="${k.from}",restrict,command="${deploy}/bin/personal-app-deploy" ${k.key}''
      ) config.personal-app.deployKeys;
    };
    users.groups.personal-app-deploy = { };

    systemd.tmpfiles.rules = [
      "d ${state} 0700 personal-app personal-app -"
      "d ${code} 0755 personal-app-deploy personal-app-deploy -"
      "d ${tray} 0770 personal-app personal-app -"
    ];

    # The deploy user may restart the app, nothing else.
    security.polkit.enable = true;
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "personal-app.service" &&
            action.lookup("verb") == "restart" &&
            subject.user == "personal-app-deploy") {
          return polkit.Result.YES;
        }
      });
    '';

    # Apple's push key. Only the app gets it, as a credential.
    sops.secrets.apns_key = { };

    systemd.services.personal-app-setup = {
      description = "personal-app: folders, and the one-time copy out of the user's home";
      after = [ "systemd-tmpfiles-setup.service" "systemd-tmpfiles-resetup.service" ];
      before = [ "personal-app.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${setup}/bin/personal-app-setup";
        TimeoutStartSec = "30min";
      };
    };

    # systemd holds the socket, so a restart drops no requests.
    systemd.sockets.personal-app = {
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = socket;
        SocketUser = config.services.nginx.user;
        SocketMode = "0600";
      };
    };

    systemd.services.personal-app = {
      description = "personal-app backend (voice notes, reading list, health, mini-apps)";
      after = [ "network.target" "personal-app-setup.service" "personal-app.socket" ];
      requires = [ "personal-app-setup.service" "personal-app.socket" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.ffmpeg-headless pkgs.whisper-cpp pkgs.python3Packages.trafilatura tts apns ];
      environment.PYTHONUNBUFFERED = "1";
      serviceConfig = {
        Type = "simple";
        User = "personal-app";
        Group = "personal-app";
        ExecStart = lib.concatStringsSep " " [
          "${pkgs.python3}/bin/python3 -I ${current}/server/app.py"
          "--data ${state}/data --notes ${state}/voice-notes --tray ${tray}"
          "--model ${state}/models/ggml-small.en.bin --web ${current}/web"
        ];
        LoadCredential = "apns_key:${config.sops.secrets.apns_key.path}";
        Restart = "on-failure";
        RestartSec = 10;
        # Transcription is CPU-heavy; let everything else go first.
        Nice = 10;
        MemoryMax = "4G";
        UMask = "0077"; # the tray's ACLs decide there, not this
        ProtectHome = true;
        ReadWritePaths = [ state tray ];
      } // import ../hardening.nix;
    };

    # Publishes queued Camera posts to the blog (server/camera_publish.py). Its
    # clone of the website is in the user's home, where the app can't write: a git
    # folder that the app could change would run the app's hooks as the user.
    # The script is run from the user's own copy of the code for the same reason: a
    # deploy key reaches the app, not the user's account.
    # Each job is removed from outbox/ whether it worked or not, so the path unit
    # can't loop.
    systemd.services.personal-app-blog-publish = {
      description = "publish queued personal-app Camera posts to the blog";
      path = [ pkgs.git ];
      serviceConfig = {
        Type = "oneshot";
        User = username;
        ExecStart = "${pkgs.python3}/bin/python3 -I ${home}/server/camera_publish.py --data ${tray}/camera --repo /home/${username}/.local/share/personal-app-blog/website";
        TimeoutStartSec = "15min";
      };
    };
    systemd.paths.personal-app-blog-publish = {
      wantedBy = [ "paths.target" ];
      pathConfig.DirectoryNotEmpty = "${tray}/camera/outbox";
    };

    systemd.services.personal-app-signin = {
      description = "personal-app: sign Ask in to T3 Code with the code in the tray";
      serviceConfig = {
        Type = "oneshot";
        User = "personal-app";
        ExecStart = "${signinApp}/bin/personal-app-signin";
        ProtectHome = true;
        ReadWritePaths = [ state tray ];
        TimeoutStartSec = "2min";
      } // import ../hardening.nix;
    };
    systemd.paths.personal-app-signin = {
      wantedBy = [ "paths.target" ];
      pathConfig.PathExists = "${tray}/signin/code";
    };
    systemd.user.services.personal-app-signin-code = {
      description = "personal-app: a fresh T3 Code sign-in for Ask";
      unitConfig.ConditionUser = username;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${signinUser}/bin/personal-app-signin-code";
      };
    };
    systemd.user.timers.personal-app-signin-code = {
      description = "Ask's T3 Code sign-in, every ten days";
      unitConfig.ConditionUser = username;
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-01,11,21 05:20:00";
        Persistent = true;
      };
    };
  };
}
