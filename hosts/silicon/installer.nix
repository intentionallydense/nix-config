# Installer USB for silicon: the stock minimal (text-only) NixOS ISO plus
# Tailscale and our SSH keys, so tin can reach it from anywhere and run
# nixos-anywhere. No auth key is baked in: at the console, `sudo tailscale up`
# and approve the printed link on another device.
#
#   nix build .#silicon-installer
#   sudo dd if=result/iso/*.iso of=/dev/sdX bs=4M status=progress oflag=sync
{
  lib,
  modulesPath,
  pkgs,
  adminKeys,
  ...
}:
{
  imports = [ (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix") ];

  networking.hostName = "silicon-installer";

  services.tailscale.enable = true;

  # The stock installer leaves sshd stopped until someone sets a password;
  # with keys baked in, start it at boot.
  systemd.services.sshd.wantedBy = lib.mkForce [ "multi-user.target" ];
  users.users.root.openssh.authorizedKeys.keys = adminKeys;
  users.users.nixos.openssh.authorizedKeys.keys = adminKeys;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # nixos-anywhere fetches nixos-facter on the target otherwise.
  environment.systemPackages = [ pkgs.nixos-facter ];

  image.baseName = lib.mkForce "silicon-installer";
}
