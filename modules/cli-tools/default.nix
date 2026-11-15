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
