# personal-app: backend for the "Tin" iPhone app (code in ~/personal-app).
#
# Serves the mini-apps in web/ and takes voice-note uploads, which it
# transcribes locally with whisper.cpp into voice-notes/YYYY-MM-DD/. Anything
# else devices send (reading list, Apple Health, jet-lag trips) goes under
# data/. Saved articles are turned into markdown with trafilatura, then read
# aloud with Kokoro (personal-app-tts; model in models/kokoro, fetched by
# server/fetch-tts.sh).
#
# Camera mini-app: the Mac uploads blog-ready photos from the camera card;
# posting queues a job in data/camera/outbox/, and personal-app-blog-publish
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
# Used by: tin.
{ pkgs, username, ... }:
let
  dir = "/home/${username}/personal-app";
  ttsPython = pkgs.python3.withPackages (ps: [ ps.kokoro ps.soundfile ps.spacy-models.en_core_web_sm ]);
  # Kokoro + PyTorch live here rather than in the service's own python, which
  # stays stdlib-only. torch wants a writable cache dir; PrivateTmp gives one.
  tts = pkgs.writeShellScriptBin "personal-app-tts" ''
    export XDG_CACHE_HOME=/tmp/cache
    exec ${ttsPython}/bin/python3 -I ${dir}/server/tts.py "$@"
  '';
  # Push notifications (server/push.py): APNs needs HTTP/2 and ES256 JWTs, which
  # the stdlib can't do, so sends go through this helper's own python.
  apnsPython = pkgs.python3.withPackages (ps: [ ps.httpx ps.h2 ps.pyjwt ps.cryptography ]);
  apns = pkgs.writeShellScriptBin "personal-app-apns" ''
    exec ${apnsPython}/bin/python3 -I ${dir}/server/apns_send.py "$@"
  '';
in
{
  # Must exist before the service starts: BindPaths is set up first.
  systemd.tmpfiles.rules = [
    "d ${dir}/voice-notes 0700 ${username} users -"
    "d ${dir}/data 0700 ${username} users -"
    "d ${dir}/data/camera 0700 ${username} users -"
    "d ${dir}/data/camera/outbox 0700 ${username} users -"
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
    description = "personal-app backend (voice notes, reading list, health, mini-apps)";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.ffmpeg-headless pkgs.whisper-cpp pkgs.python3Packages.trafilatura tts apns ];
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

  # Publishes queued Camera posts to the blog (server/camera_publish.py; it
  # keeps its own clone in data/camera/website). Each job is removed from
  # outbox/ whether it worked or not, so the path unit can't loop.
  systemd.services.personal-app-blog-publish = {
    description = "publish queued personal-app Camera posts to the blog";
    path = [ pkgs.git ];
    serviceConfig = {
      Type = "oneshot";
      User = username;
      ExecStart = "${pkgs.python3}/bin/python3 -I ${dir}/server/camera_publish.py";
      TimeoutStartSec = "15min";
    };
  };
  systemd.paths.personal-app-blog-publish = {
    wantedBy = [ "paths.target" ];
    pathConfig.DirectoryNotEmpty = "${dir}/data/camera/outbox";
  };
}
