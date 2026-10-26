# Calibre-Web on 127.0.0.1:8084, served to the tailnet as
# https://books.intentiondense.net (modules/tailnet-https). USB device sync
# belongs on the laptop.
{
  pkgs,
  username,
  bookLibraryDir,
  ...
}:
let
  bookDir = bookLibraryDir;
  # NB: no spaces in this path. systemd splits ReadWritePaths on whitespace,
  # so "Calibre Library" gets truncated and fails namespace setup with
  # `status=226/NAMESPACE`. Calibre doesn't care what the dir is called.
  libraryDir = "${bookDir}/library";
in
{
  # calibre's default build pulls in piper-tts → pyopenjtalk, which isn't in
  # cache.nixos.org and failed to build here (2026-10-24). The speechSupport = false variant is
  # cached and keeps calibre on the current nixpkgs libraries (it parses
  # untrusted ebooks). Calibre-Web doesn't use text-to-speech.
  nixpkgs.overlays = [
    (_: prev: { calibre = prev.calibre.override { speechSupport = false; }; })
  ];

  # --- Calibre-Web: book library web UI ---
  # First-run admin: admin / admin123 — log in and change ASAP.
  # Localhost only; nginx's books. vhost is the tailnet front door.
  services.calibre-web = {
    enable = true;
    openFirewall = false;
    listen.ip = "127.0.0.1";
    listen.port = 8084; # modules/alerts probes localhost:8084
    options = {
      calibreLibrary = libraryDir;
      enableBookUploading = true;        # upload epubs from the web UI on any device
      enableBookConversion = true;       # format conversion via ebook-convert
      enableKepubify = true;             # let the web UI's "Send to Kobo" use kepubify too
    };
  };
  # calibre-web user needs to read/write the book library.
  # Shares the media group with the music services.
  users.users.calibre-web.extraGroups = [ "media" ];
  # Permit library writes while retaining the upstream home-directory sandbox.
  systemd.services.calibre-web.serviceConfig.ReadWritePaths = [ libraryDir ];
  systemd.tmpfiles.rules = [
    "d ${bookDir} 3775 ${username} media -" # +t: see modules/music
  ];

  # --- Library bootstrap ---
  # Upstream calibre-web's ExecStartPre fails fast if metadata.db is absent,
  # so we run calibredb once before calibre-web to create an empty library on
  # first boot. Idempotent — no-op if metadata.db already exists.
  systemd.services.books-init = {
    description = "Bootstrap empty Calibre library on first run";
    wantedBy = [ "multi-user.target" ];
    before = [ "calibre-web.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = username;
      Group = "media";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "books-init" ''
        set -eu
        LIB="${libraryDir}"
        mkdir -p "$LIB"
        if [ ! -f "$LIB/metadata.db" ]; then
          echo "books-init: initializing empty calibre library at $LIB"
          # `calibredb list` against a missing library creates metadata.db
          ${pkgs.calibre}/bin/calibredb list --library-path="$LIB" >/dev/null
          chgrp -R media "$LIB" || true
          chmod -R g+rwX "$LIB" || true
        fi
      '';
    };
  };
  systemd.services.calibre-web.requires = [ "books-init.service" ];
  systemd.services.calibre-web.after = [ "books-init.service" ];

  # Command-line conversion tools for the book library.
  environment.systemPackages = [
    pkgs.calibre        # calibredb, ebook-convert
    pkgs.kepubify       # .epub → .kepub.epub for stock-firmware kobos
  ];

}
