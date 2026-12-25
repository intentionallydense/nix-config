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
# Those run as the user and share this origin: a page of theirs, once opened, can
# ask the app anything the browser could. A name of their own would close that.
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
      head=$(git --git-dir=repo.git rev-parse refs/heads/master 2>/dev/null || true)
      if [ -n "$head" ] && [ "$rev" != "$head" ]; then
        echo "skipping $rev (master already moved on to $head)"
        exit 0
      fi
      new=releases/$rev
      if [ ! -d "$new" ]; then
        rm -rf "$new.part"; mkdir -p "$new.part"
        if ! (
          # && because set -e means nothing inside an `if`
          git --git-dir=repo.git archive "$rev" | tar x -C "$new.part" &&
          python3 -I - "$new.part"/server/*.py <<'PY'
      import sys
      for f in sys.argv[1:]:
          compile(open(f, encoding="utf-8").read(), f, "exec")
      PY
        ); then
          rm -rf "$new.part"
          exit 1
        fi
        mv -T "$new.part" "$new"
      fi
      touch "$new"
      old=$(readlink current || true)
      point() { ln -sfn "$1" current.new; mv -T current.new current; }
      up() {
        systemctl reset-failed personal-app.service 2>/dev/null || true
        systemctl restart personal-app.service || return 1
        sleep 6
        systemctl is-active -q personal-app.service && [ "$(systemctl show -p NRestarts --value personal-app.service)" = 0 ]
      }
      point "$new"
      if up; then
        echo "live: $rev"
        find releases -mindepth 1 -maxdepth 1 ! -name '*.part' -printf '%T@ %p\n' | sort -rn | tail -n +6 | cut -d' ' -f2- \
          | while read -r d; do [ "$d" = "$(readlink current)" ] || [ "$d" = "$old" ] || rm -rf "$d"; done
      elif [ -n "$old" ] && [ "$old" != "$new" ]; then
        point "$old"
        systemctl reset-failed personal-app.service 2>/dev/null || true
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
    runtimeInputs = [ pkgs.git pkgs.coreutils pkgs.util-linux config.systemd.package ];
    text = ''
      case ''${SSH_ORIGINAL_COMMAND:-} in
        "git-receive-pack '"*) exec git -c core.hooksPath=${hooks} -c receive.denyDeletes=true -c receive.denyNonFastForwards=true receive-pack ${code}/repo.git ;;
        "git-upload-pack '"*) exec git upload-pack ${code}/repo.git ;;
        restart)
          exec 9>${code}/lock; flock 9
          systemctl reset-failed personal-app.service 2>/dev/null || true
          systemctl restart personal-app.service
          ;;
        status) readlink ${current}; systemctl show personal-app.service -p ActiveState -p ActiveEnterTimestamp -p NRestarts ;;
        *) echo "this key can: git push, git fetch, restart, status" >&2; exit 2 ;;
      esac
    '';
  };

  # Ask's sign-in to T3 Code lasts 30 days, and T3 gives no way to extend one. So
  # every ten days the user's side makes a code (good once, for 5 minutes) and
  # leaves it in the tray; the app's side signs in with it (server/ask.py
  # --tray-signin, via tray.py O_NOFOLLOW); then the user's side ends the sign-ins
  # before. The app never sees T3's files, the user never sees the app's sign-in.
  signinUser = pkgs.writers.writePython3Bin "personal-app-signin-code" { flakeIgnore = [ "E501" ]; } ''
    import errno
    import json
    import os
    import secrets
    import stat
    import subprocess
    import sys
    import time
    from pathlib import Path

    home = Path.home() / ".t3"
    version = json.loads((home / "userdata/server-runtime.json").read_text())["serverVersion"]
    t3 = str(home / "runtime/versions" / version / "t3")
    label = "Tin Ask (personal-app) "  # server/ask.py
    box = Path("${tray}/signin")


    def open_box_fd() -> int:
        if box.is_symlink():
            raise SystemExit(f"refusing symlink tray dir: {box}")
        return os.open(box, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)


    def clear_entry(dfd: int, name: str) -> None:
        try:
            st = os.lstat(name, dir_fd=dfd)
        except FileNotFoundError:
            return
        if stat.S_ISDIR(st.st_mode):
            sub = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=dfd)
            try:
                for ent in list(os.scandir(sub)):
                    clear_entry(sub, ent.name)
            finally:
                os.close(sub)
            os.rmdir(name, dir_fd=dfd)
        else:
            os.unlink(name, dir_fd=dfd)


    def is_reg(dfd: int, name: str) -> bool:
        try:
            return stat.S_ISREG(os.lstat(name, dir_fd=dfd).st_mode)
        except FileNotFoundError:
            return False


    def read_reg(dfd: int, name: str) -> str:
        try:
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dfd)
        except OSError as e:
            if e.errno in (errno.ELOOP, errno.ENXIO, errno.ENOENT):
                return ""
            raise
        with os.fdopen(fd, "rb") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                return ""
            return f.read(512).decode("utf-8", errors="replace").strip()


    def auth(*args):
        out = subprocess.run([t3, "auth", *args], check=True, capture_output=True, text=True, timeout=60).stdout
        return json.loads(out) if "--json" in args else None


    def signins():
        return sorted((s for s in auth("session", "list", "--json") if ((s.get("client") or {}).get("label") or "").startswith(label)),
                      key=lambda s: s["issuedAt"])


    before = {s["sessionId"] for s in signins()}
    code = auth("pairing", "create", "--scope", "orchestration:read", "--scope", "orchestration:operate",
                "--ttl", "5m", "--label", "Tin Ask sign-in code", "--json")["credential"]
    dfd = open_box_fd()
    try:
        for stale in ("ok", "err", "code"):
            clear_entry(dfd, stale)
        tmp = f".code.{secrets.token_hex(8)}"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o666, dir_fd=dfd)
        with os.fdopen(fd, "wb") as f:
            f.write(code.encode("utf-8"))
        os.replace(tmp, "code", src_dir_fd=dfd, dst_dir_fd=dfd)
        for _ in range(90):
            time.sleep(1)
            if is_reg(dfd, "err"):
                detail = read_reg(dfd, "err")
                clear_entry(dfd, "err")
                clear_entry(dfd, "code")
                raise SystemExit(f"the app rejected sign-in: {detail or 'failed'}")
            new = [s for s in signins() if s["sessionId"] not in before]
            # written only once the app has tried the new one (ask.py checks it, then replaces the old)
            if new and is_reg(dfd, "ok"):
                break
        else:
            clear_entry(dfd, "code")
            raise SystemExit("the app did not sign in; the sign-in from before still stands")
        clear_entry(dfd, "ok")
    finally:
        os.close(dfd)
    for s in before:
        auth("session", "revoke", s)
    print(f"signed in until {new[-1]['expiresAt']}; ended {len(before)} from before", file=sys.stdout)
  '';

  # Safe dir_fd + O_NOFOLLOW copier for one-time migration out of ${home}.
  # Refuses top-level symlinks outright and never follows or copies symlinks,
  # FIFOs, sockets, or device nodes anywhere inside the tree.
  copyNofollow = pkgs.writers.writePython3 "personal-app-copy-nofollow" { flakeIgnore = [ "E501" ]; } ''
    import errno
    import os
    import shutil
    import stat
    import sys

    DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    FILE_READ_FLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    FILE_WRITE_FLAGS = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC


    def open_dir(path: str) -> int:
        try:
            return os.open(path, DIR_FLAGS)
        except OSError as e:
            if e.errno in (errno.ELOOP, errno.ENOTDIR):
                raise SystemExit(f"personal-app-setup: refusing symlink or non-directory {path}")
            raise


    def copy_dir_fd(sfd: int, dfd: int, rel: str, skip_rels: set[str], strict_top: set[str]) -> None:
        with os.scandir(sfd) as it:
            entries = sorted(list(it), key=lambda e: e.name)
        for ent in entries:
            child_rel = f"{rel}/{ent.name}" if rel else ent.name
            if child_rel in skip_rels:
                continue
            st = os.lstat(ent.name, dir_fd=sfd)
            if stat.S_ISDIR(st.st_mode):
                try:
                    os.mkdir(ent.name, 0o700, dir_fd=dfd)
                except FileExistsError:
                    pass
                c_sfd = os.open(ent.name, DIR_FLAGS, dir_fd=sfd)
                try:
                    c_dfd = os.open(ent.name, DIR_FLAGS, dir_fd=dfd)
                    try:
                        copy_dir_fd(c_sfd, c_dfd, child_rel, skip_rels, strict_top)
                        os.utime(c_dfd, ns=(st.st_atime_ns, st.st_mtime_ns))
                    finally:
                        os.close(c_dfd)
                finally:
                    os.close(c_sfd)
            elif stat.S_ISREG(st.st_mode):
                rfd = os.open(ent.name, FILE_READ_FLAGS, dir_fd=sfd)
                try:
                    if not stat.S_ISREG(os.fstat(rfd).st_mode):
                        continue
                    os.set_blocking(rfd, True)
                    wfd = os.open(ent.name, FILE_WRITE_FLAGS, st.st_mode & 0o777, dir_fd=dfd)
                    try:
                        with os.fdopen(rfd, "rb", closefd=False) as rf, os.fdopen(wfd, "wb", closefd=False) as wf:
                            shutil.copyfileobj(rf, wf, 1024 * 1024)
                        os.utime(wfd, ns=(st.st_atime_ns, st.st_mtime_ns))
                    finally:
                        os.close(wfd)
                finally:
                    os.close(rfd)
            else:
                if child_rel in strict_top:
                    raise SystemExit(f"personal-app-setup: refusing non-directory/symlink at {child_rel}")
                print(f"personal-app-setup: skipping non-regular entry {child_rel}", file=sys.stderr)


    def main() -> None:
        src, dst = sys.argv[1], sys.argv[2]
        skip = set(sys.argv[3].split(",")) if len(sys.argv) > 3 and sys.argv[3] else set()
        strict = set(sys.argv[4].split(",")) if len(sys.argv) > 4 and sys.argv[4] else set()
        if os.path.islink(src):
            raise SystemExit(f"personal-app-setup: refusing symlink source {src}")
        if not os.path.exists(src):
            return
        os.makedirs(dst, mode=0o700, exist_ok=True)
        sfd = open_dir(src)
        try:
            dfd = open_dir(dst)
            try:
                copy_dir_fd(sfd, dfd, "", skip, strict)
            finally:
                os.close(dfd)
        finally:
            os.close(sfd)


    if __name__ == "__main__":
        main()
  '';

  # Runs once, before the first start: makes the folders and copies the data out of
  # the user's home. The old folder stays as it was, which is also the way back.
  # Only once, because it is root: copyNofollow walks ${home} via dir_fd + O_NOFOLLOW
  # so root never traverses or copies symlinks or special files from ${home}.
  setup = pkgs.writeShellApplication {
    name = "personal-app-setup";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.git pkgs.acl pkgs.util-linux ];
    text = ''
      [ ! -e ${state}/.ready ] || exit 0

      if [ -L ${home} ] || [ -L ${home}/data ] || [ -L ${home}/server ]; then
        echo "personal-app-setup: refusing symlinked ${home}, data/, or server/" >&2
        exit 1
      fi
      if [ ! -d ${home}/data ] || [ ! -d ${home}/server ]; then
        echo "nothing to start from: ${home} has no data/ and server/ (after a loss, restore them there first)" >&2
        exit 1
      fi

      rm -rf ${state}/data ${state}/voice-notes ${state}/models
      mkdir -p ${state}/data ${state}/voice-notes ${state}/models
      ${copyNofollow} ${home}/data ${state}/data "push/AuthKey.p8,camera/website" "push,drop,usage,camera,gpu,gpu/queue"
      for d in voice-notes models; do
        ${copyNofollow} ${home}/$d ${state}/$d "" ""
      done

      mkdir -p ${tray}/gpu
      for d in drop usage camera gpu/queue; do
        rm -rf "${tray:?}/$d"
        if [ -d ${state}/data/$d ] && [ ! -L ${state}/data/$d ]; then
          mv ${state}/data/$d ${tray}/$d
        else
          mkdir -p ${tray}/$d
        fi
      done
      mkdir -p ${tray}/camera/{outbox,jobs,photos} ${tray}/signin
      chown -hR personal-app:personal-app ${state} ${tray}
      # Both sides may read and write everything inside each tray slot, whoever made
      # it. Top directories (${tray} and ${tray}/gpu) grant traverse (`x`) only so
      # neither side can rename a slot directory away.
      setfacl -m "u:${username}:x" ${tray}/gpu
      for d in drop usage camera gpu/queue signin; do
        setfacl -R -P -m "u:${username}:rwX,u:personal-app:rwX" ${tray}/$d
        find ${tray}/$d -type d -exec setfacl -m "d:u:${username}:rwX,d:u:personal-app:rwX" {} +
      done

      if [ ! -e ${code}/repo.git ]; then
        setpriv --reuid=personal-app-deploy --regid=personal-app-deploy --clear-groups \
          env HOME=${code} git init -q --bare -b master ${code}/repo.git
      fi
      if [ ! -e ${current} ]; then # what is in the user's folder, so the app runs before the first push
        rm -rf ${code}/releases/first
        mkdir -p ${code}/releases/first
        for d in server web; do
          ${copyNofollow} ${home}/$d ${code}/releases/first/$d "" ""
        done
        chmod -R u=rwX,go=rX ${code}/releases/first
        ln -sfn releases/first ${current}
        chown -hR personal-app-deploy:personal-app-deploy ${code}/releases ${current}
      fi

      # The top comes last, and not from tmpfiles, which runs before this: until here
      # the user can't get in, so there is nobody to swap a folder under root's feet.
      setfacl -m "u:${username}:x" ${tray}
      touch ${state}/.ready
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

    # The deploy user may restart (and clear start-limit failure state on) the app, nothing else.
    security.polkit.enable = true;
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "personal-app.service" &&
            (action.lookup("verb") == "restart" || action.lookup("verb") == "reset-failed") &&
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
      unitConfig.StartLimitIntervalSec = 0; # RestartSec=10 already bounds crash-loops; rapid deploys/rollbacks must not trip start-limit
      path = [ pkgs.ffmpeg-headless pkgs.whisper-cpp pkgs.python3Packages.trafilatura tts apns ];
      environment.PYTHONUNBUFFERED = "1";
      serviceConfig = {
        Type = "simple";
        User = "personal-app";
        Group = "personal-app";
        ExecStart = lib.concatStringsSep " " [
          "${pkgs.python3}/bin/python3 -I ${current}/server/app.py"
          "--data ${state}/data --notes ${state}/voice-notes --tray ${tray}"
          "--model ${pkgs.callPackage ../whisper-model.nix { }} --web ${current}/web"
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
        ExecStart = "${pkgs.python3}/bin/python3 -I ${current}/server/ask.py signin --data ${state}/data --tray-signin ${tray}/signin";
        ProtectHome = true;
        ReadWritePaths = [ state tray ];
        IPAddressDeny = "any";
        IPAddressAllow = [ "localhost" "100.65.236.26" "fd7a:115c:a1e0::635:ec1b" ];
        MemoryMax = "256M";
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
