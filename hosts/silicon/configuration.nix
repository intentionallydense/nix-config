# silicon — old HP Ryzen 7 gaming PC at the parents' house; second/backup box
# to tin. Headless, reached over Tailscale. Installed with nixos-anywhere from
# tin using the ISO built from ./installer.nix (see ./README.md).
{
  pkgs,
  lib,
  config,
  username,
  hostname,
  adminKeys,
  deployKeys,
  ...
}:
{
  # An empty list would lock root out of SSH on the next deploy.
  assertions = [
    {
      assertion = deployKeys != [ ];
      message = "flake.nix deployKeys is empty: add ~/.ssh/silicon-deploy.pub before deploying silicon.";
    }
  ];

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
    # Console login for whoever is at the keyboard (SSH stays key-only).
    hashedPasswordFile = config.sops.secrets.iodide_password_hash.path;
  };
  # silicon decrypts only secrets/silicon.yaml, with its own host key.
  sops = {
    defaultSopsFile = ../../secrets/silicon.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets.iodide_password_hash.neededForUsers = true;
  };
  # Root takes only the passphrase-protected deploy key (sylvia's
  # ~/.ssh/silicon-deploy on tin): `nixos-rebuild --target-host root@silicon` works, but needs
  # the user present to unlock it. tin runs agents and internet-facing
  # services, and silicon holds its backups, so tin's everyday key must not be
  # root here. The installer (./installer.nix) keeps adminKeys for reinstalls.
  users.users.root.openssh.authorizedKeys.keys = deployKeys;
  # sudo asks for iodide's password (iodide_password_hash), so the everyday
  # key on tin gets a normal user, not root.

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
    # No Tailscale SSH: it trusts every process on a permitted machine, so
    # sshd's keys decide who gets in, over the tailnet and the LAN alike.
    extraSetFlags = [ "--ssh=false" ];
  };
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  # Unattended box at someone else's house: never sleep, reboot itself out of
  # a kernel panic. (BIOS "restore on AC power loss = On" covers outages.)
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
  };
  boot.kernelParams = [
    "panic=30"
    # First-gen Ryzen (this is a 1700) is known to hard-lock at idle in deep
    # C-states. silicon froze twice on 2026-10-20/21 with nothing in the
    # journal; capping at C1 is the usual workaround, at a few watts' cost.
    "processor.max_cstate=1"
  ];
  # A hard lockup isn't a panic, so panic=30 never fires. The board's SP5100
  # TCO hardware watchdog reboots the box if systemd stops petting it.
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "5min";
  };

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  system.stateVersion = "26.11";
}
