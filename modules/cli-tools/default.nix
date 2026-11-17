# cli-tools: everyday command-line tools, on PATH for every user.
#
# Picked on 2026-11-15 from what agents kept pulling in ad hoc with
# `nix shell nixpkgs#…` (counted across past Claude Code sessions). Small,
# general tools belong here so every shell and project sees the same versions.
# Libraries and project-specific stacks stay in project shells: Python
# packages, gdal, jekyll, firebase-tools, gcloud.
#
# Several of these parse untrusted files (yt-dlp, gallery-dl, imagemagick,
# exiftool, poppler, chromium). They run as the calling user like any CLI;
# anything that runs them unattended on outside data should do it in a
# sandboxed service, not from here.
#
# Used by: tin.
{ pkgs, ... }:
{
  # curl-impersonate (pulled in by yt-dlp and gallery-dl through curl-cffi)
  # builds its own vendored brotli, and nixpkgs' 2.1.1 pins brotli 1.2.0:
  # CVE-2026-111497, a decoder out-of-bounds write reachable from any
  # server's brotli-encoded response. Upstream fixed it in 2.3.1 by moving to
  # brotli 1.2.1; this swaps in that tarball. The system brotli is already
  # 1.2.1 and does not cover this copy.
  # Drop this once nixpkgs' curl-impersonate is >= 2.3.1 (the build fails on
  # the replace-fail below when the pinned hash changes, as a reminder).
  nixpkgs.overlays = [
    (_: prev: {
      curl-impersonate = prev.curl-impersonate.overrideAttrs (old:
        let
          brotli121 = prev.fetchurl {
            url = "https://github.com/google/brotli/archive/refs/tags/v1.2.1.tar.gz";
            hash = "sha256-mNNdEaeNxFOuu30Qw3SPP3P/eMgmfA3Gl7hjH2e/fo8=";
          };
        in
        {
          postPatch =
            builtins.replaceStrings
              [ "${old.passthru.deps."brotli-1.2.0.tar.gz"}" ]
              [ "${brotli121}" ]
              old.postPatch
            + ''
              substituteInPlace CMakeLists.txt \
                --replace-fail 'SHA256=816c96e8e8f193b40151dad7e8ff37b1221d019dbcb9c35cd3fadbfe6477dfec' \
                               'SHA256=98d35d11a78dc453aebb7d10c3748f3f73ff78c8267c0dc697b8631f67bf7e8f'
            '';
        });
    })
  ];

  environment.systemPackages = with pkgs; [
    # basics
    jq
    yq-go
    sqlite # sqlite3
    wget
    file
    fd
    htop
    zip
    unzip
    dnsutils # dig, nslookup
    html2text

    # dev and repo hygiene
    shellcheck
    hadolint
    ruff
    gitleaks
    nvd # diff two system closures: nvd diff /run/current-system result

    # documents
    poppler-utils # pdftotext, pdfinfo, pdftoppm
    librsvg # rsvg-convert

    # media (ffmpeg comes from modules/music)
    yt-dlp
    gallery-dl
    imagemagick
    gifsicle
    exiftool
    mediainfo
    libwebp
    potrace
    sox

    # headless browser for screenshots and scraping
    chromium
  ];
}
