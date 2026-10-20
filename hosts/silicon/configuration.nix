# silicon — old HP Ryzen 7 gaming PC at the parents' house; second/backup box
# to tin. Headless, reached over Tailscale. Installed with nixos-anywhere from
# tin using the ISO built from ./installer.nix (see ./README.md).
{
  pkgs,
  lib,
  username,
  hostname,
  adminKeys,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
    ../../fish.nix
  ];

  networking.hostName = hostname;

  users.users.${username} = {
    isNormalUser = true;
    homeMode = "0700";
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    shell = pkgs.fish;
    openssh.authorizedKeys.keys = adminKeys;
  };
  # nixos-anywhere installs and `nixos-rebuild --target-host root@silicon`
  # deploys from tin, so root takes the same keys.
  users.users.root.openssh.authorizedKeys.keys = adminKeys;
  # Key-only SSH, so passwordless sudo costs nothing and keeps remote
  # deploys non-interactive.
  security.sudo.wheelNeedsPassword = false;

  programs.fish.enable = true;
  programs.git.enable = true;
  nixpkgs.config.allowUnfree = true;

  environment.systemPackages = with pkgs; [
    tmux
    htop
    smartmontools # old disks: `smartctl -a` before trusting them with backups
    restic
  ];
  environment.enableAllTerminfo = true;

  time.timeZone = "Europe/London";
  i18n.defaultLocale = "en_GB.UTF-8";
  services.journald.settings.Journal.SystemMaxUse = "1G";

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      trusted-users = [
        "root"
        username
      ];
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };
    optimise.automatic = true;
    channel.enable = false;
  };

  # ===========================================================================
  # Networking — home LAN over Wi-Fi or Ethernet; tailnet-gated firewall.
  # ===========================================================================
  # NetworkManager so Wi-Fi can be joined at the console (`nmtui`). The
  # network password is on-box state (/etc/NetworkManager/system-connections),
  # never in this public repo.
  networking.networkmanager.enable = true;
  # Don't let Wi-Fi power saving drop an unattended server off the network.
  networking.networkmanager.wifi.powersave = false;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
    # Unlike tin (public NIC), the LAN is a NAT'd home network: keep key-only
    # SSH open there as a fallback for when Tailscale is down.
    openFirewall = true;
  };

  services.tailscale = {
    enable = true;
    useRoutingFeatures = "client";
    extraSetFlags = [ "--ssh" ];
  };
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  # Unattended box at someone else's house: never sleep, reboot itself out of
  # a kernel panic. (BIOS "restore on AC power loss = On" covers outages.)
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
  };
  boot.kernelParams = [ "panic=30" ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  system.stateVersion = "26.11";
}
