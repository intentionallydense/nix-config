{ pkgs, ... }:
# Rootless Docker for the main user, from the flake instead of the user nix
# profile. Until 2026-10 docker, docker-compose, fuse-overlayfs, rootlesskit
# and slirp4netns sat in ~/.nix-profile (installed July, never updated), which
# dragged stale openssl 3.6.2 / glibc 2.42 / systemd 260 copies onto tin.
#
# The settings match the old hand-rolled unit (conference-swarm's
# ops/docker-rootless.service) so existing images and volumes carry over:
# same data-root (see the tmpfiles rule in configuration.nix for why it is
# /var/lib/docker and not under /home) and the same storage driver. The
# socket is still $XDG_RUNTIME_DIR/docker.sock, which the `rootless` docker
# context points at. The user unit is now docker.service.
{
  virtualisation.docker.rootless = {
    enable = true;
    setSocketVariable = true;
    daemon.settings = {
      data-root = "/var/lib/docker";
      storage-driver = "fuse-overlayfs";
    };
    extraPackages = [ pkgs.fuse-overlayfs ];
  };

  # The docker package ships the `docker compose` plugin; this keeps the
  # standalone `docker-compose` command that was in the profile.
  environment.systemPackages = [ pkgs.docker-compose ];
}
