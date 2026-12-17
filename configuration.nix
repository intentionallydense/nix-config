# tin — single-host NixOS media and messaging server.
{
  pkgs,
  lib,
  config,
  username,
  hostname,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ./disko.nix
    ./fish.nix
    ./modules/music
    ./modules/books
    ./modules/mullvad-egress
    ./modules/alerts
    ./modules/slskd-watchdog
    ./modules/restic-backup
    ./modules/matrix
    ./modules/tailnet-https
    ./modules/swarmwatch
    ./modules/agent-board
    ./modules/forecasts
    ./modules/loom
    ./modules/personal-app
    ./modules/with-secret
    ./modules/grokbot-share
    ./modules/inventory
    ./modules/update-status
    ./modules/grokbot-reading
    ./modules/tailscale-sandbox
    ./modules/nix-build-network
    ./modules/usage-report
    ./modules/nix-ld
    ./modules/antigravity-acp
    ./modules/uv-cooldown
    ./modules/admin-account
    ./modules/docker-rootless
    ./modules/immich-storage
    ./modules/vastai
    ./modules/colab
    ./modules/cli-tools
    ./modules/audiostat
    ./modules/moment-marker
    ./modules/iridium
    ./modules/ligand
  ];

  networking.hostName = hostname;

  # ===========================================================================
  # Lean headless base — the essentials common.nix provides, minus the desktop.
  # ===========================================================================
  users.users.${username} = {
    isNormalUser = true;
    # Libraries live in /srv/media (see flake.nix tinSettings), so no service
    # ever needs to traverse $HOME — no ACL hack, plain private home.
    homeMode = "0700";
    # No wheel: agents run as this user. sudo is modules/admin-account's job.
    extraGroups = [ "media" ]; # media group defined below (was: modules/server/media)
    shell = pkgs.fish;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEYGcVBpRE3t9VVEq8Mbq7wtf7YkbG4PaTYGzLSayPdk sylvia@germanium"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE6c6oaNTcXTejsYTdxBegVyHUwfFz9XLOAYFMh3gfgO termius@silly"
      # The agent box (hel-agent), for old experiment files; only from its tailnet IP.
      "from=\"100.117.80.38\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID8x+0qy2rNps5MTENrVaMbSgqzIpVzjy6PJZPLWmyh8 claude@hel-agent"
    ];
  };
  # No SSH keys for root (carbon's install/recovery key went with carbon,
  # 2026-10-24). Root is reached through modules/admin-account; break-glass is
  # the Hetzner web console.
  users.users.root.openssh.authorizedKeys.keys = [ ];

  # ===========================================================================
  # Immich: photos and machine-learning search, accessed over Tailscale.
  services.immich = {
    enable = true;
    openFirewall = false; # tailnet-only via trustedInterfaces (closes 2283 on LAN; the
                          # random worker port was never opened, so it's gated too)
    host = "0.0.0.0"; # Bind all interfaces so tailscale0 reaches it; firewall gates LAN/WAN
    machine-learning.enable = true; # Smart search, face recognition, object detection
  };

  # Shared media group — the music (navidrome, slskd) and books (calibre-web)
  # modules add their service users to this group for the /srv/media libraries.
  users.groups.media = { };

  # /srv/media (music + books) lives on its own Hetzner volume ("media", 80G),
  # off the root disk. Formatted by hand: mkfs.ext4 -L media. nofail keeps a
  # detached volume from dropping boot into emergency mode; RequiresMountsFor
  # below keeps the media services (and restic) from starting on an empty
  # /srv/media on the root disk instead.
  fileSystems."/srv/media" = {
    device = "/dev/disk/by-id/scsi-0HC_Volume_107277420";
    fsType = "ext4";
    options = [ "nofail" "noatime" ];
  };
  systemd.services = lib.genAttrs [
    "navidrome"
    "slskd"
    "music-shelf"
    "music-auto-import"
    "calibre-web"
    "books-init"
    "restic-backups-tin"
  ] (_: { unitConfig.RequiresMountsFor = [ "/srv/media" ]; });

  # music-import and the laptop's SSH echo-selection helper still use this
  # path. Preserve it even though USB device services now live on the laptop.
  systemd.tmpfiles.rules = [
    "L+ /home/${username}/music_library - - - - /srv/media/music"
    # ChatGPT mobile's SSH OS probe uses only /usr/bin:/bin in PATH.
    "L /usr/bin/uname - - - - ${pkgs.coreutils}/bin/uname"
    # Rootless Docker's data-root (~/.config/docker/daemon.json). Containers see
    # the data-root in /proc/self/mountinfo (the /etc/hosts, /etc/hostname and
    # /etc/resolv.conf binds), so keep it at the stock path, not under /home.
    "d /var/lib/docker 0710 ${username} users -"
    # The libraries: group media may write, new files keep the group (setgid), and
    # only a file's owner deletes it (sticky). "z" changes what exists and creates
    # nothing, so a missing volume stays noticeable.
    "z /srv/media/music 3775 ${username} media -"
    "z /srv/media/books 3775 ${username} media -"
  ];

  programs.fish.enable = true;
  # Git with the canonical push identity baked in system-wide (/etc/gitconfig).
  # tin had NO git identity before 2026-07 — commits made here either failed or
  # got ad-hoc identities, which is how the repo history ended up with five
  # author variants (incl. a gmail leak and the pre-2017-style noreply that
  # doesn't attribute). This is the one true profile; user-level overrides
  # (~/.gitconfig) still win if ever needed.
  programs.git = {
    enable = true; # also provides the git package (local-flake workflow:
    #                tin builds from ~/nix-config, not github main)
    config = {
      user.name = "saliva";
      user.email = "227989866+intentionallydense@users.noreply.github.com";
    };
  };
  # iodide's login shell is fish (set in the user block above). root deliberately
  # stays on bash so remote `nixos-rebuild`/tooling over SSH isn't parsed by fish.
  security.polkit.enable = true;
  nixpkgs.config.allowUnfree = true;

  # ===========================================================================
  # Always-on tooling — tin is the fleet's 24/7 box, so a tmux-wrapped `claude`
  # survives laptop sleep / SSH drops / eduroam flaps; reattach from anywhere
  # over Tailscale (`tmux new -s claude` → C-a d → `tmux attach -t claude`).
  # ===========================================================================
  environment.systemPackages = with pkgs; [
    claude-code
    codex
    tmux
    # git comes via programs.git below (with identity config)
    gh # GitHub CLI — SSH key covers push/pull; gh adds PR/issue/API access
    #    (needs one-time `gh auth login` — token is per-user state, not in repo)
    # Secrets editing on-box: `secrets-edit` decrypts/edits via tin's host key
    # as root (iodide is no longer a sops recipient — see .sops.yaml, 2026-10-25).
    # `sops`/`age` are kept for that root path and the host-key fallback.
    sops
    age
    ssh-to-age # host-key fallback: .sops.yaml comment, step "tin root"
    uv # research driver: uv-run eval scripts in ~/projects (needs nix-ld for
    #    its managed CPythons). Replaces the interim `nix profile install` —
    #    run `nix profile remove uv` after the rebuild that lands this.
  ];

  # Terminfo for every terminal we might SSH in from (ghostty, kitty, foot, …).
  # Without this, `tmux` fails on attach when TERM is a name ncurses doesn't
  # ship under that exact spelling — e.g. Ghostty advertises TERM=xterm-ghostty
  # but ncurses only carries it as `ghostty`, so a non-tmux client couldn't
  # start tmux here. Cheap (terminfo is tiny); replaces the ~/.terminfo bridge.
  environment.enableAllTerminfo = true;

  # Locale / time.
  time.timeZone = "Europe/London";
  i18n.defaultLocale = "en_GB.UTF-8";

  # Cap the persistent journal. A crash-looping unit (the retired
  # claude-remote-control bridge) grew it to ~3.8 GB; 1 GB still holds weeks
  # of normal logs for every service here.
  services.journald.settings.Journal.SystemMaxUse = "1G";

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      # Only root. A trusted user is root-equivalent (arbitrary store paths,
      # substituters, build settings), and the agents run as ${username}.
      # Rebuilds go through sudo anyway.
      trusted-users = [ "root" ];
    };
    # Weekly collection with two weeks of rollback history.
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };
    optimise.automatic = true;
    # Pure-flake box: drop the vestigial nixos-unstable channel the
    # nixos-anywhere installer left in root's profile (and its NIX_PATH).
    channel.enable = false;
  };

  # ===========================================================================
  # Networking — DHCP on the Hetzner NIC; tailnet-gated firewall.
  # ===========================================================================
  networking.useDHCP = lib.mkDefault true;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
    openFirewall = false; # not opened on the public NIC by the module itself
  };

  services.tailscale = {
    enable = true;
    useRoutingFeatures = "client";
    extraSetFlags = [
      # No Tailscale SSH: it trusts every process on a permitted machine, so
      # sshd's keys decide who gets in (over the tailnet; the public NIC stays
      # closed). Off since 2026-10-23.
      # (modules/tailscale-sandbox depends on this staying off.)
      "--ssh=false"
      # tin isn't an exit node or router (IP forwarding is off). Pinned here
      # because it was once advertised imperatively and drifted.
      "--advertise-exit-node=false"
      "--advertise-routes="
    ];
  };
  # Services bind all interfaces; the firewall admits only tailnet traffic.
  networking.firewall.trustedInterfaces = [ "tailscale0" ];
  # Matrix alone opens public 80/443 in modules/matrix for the watch client.

  # ===========================================================================
  # Boot loader — Hetzner Cloud is UEFI; systemd-boot. ESP comes from disko.
  # ===========================================================================
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  # Fallback if the cloud box won't let us write EFI vars at install:
  #   boot.loader.efi.canTouchEfiVariables = false;
  #   boot.loader.systemd-boot.efiInstallAsRemovable = true;

  # ===========================================================================
  # Sops-nix decrypts service secrets using tin's host SSH key.
  sops = {
    defaultSopsFile = ./secrets/secrets.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    # Synapse reads this at startup (registration_shared_secret_path) — only
    # ever used out-of-band by register_new_matrix_user; registration is closed.
    secrets.synapse_registration_secret = {
      owner = "matrix-synapse";
    };
    # env-file (KEY=value) with the bridge's E2EE pickle key; read by systemd
    # as root (EnvironmentFile), so default root ownership is right.
    secrets.mautrix_signal_env = { };
    secrets.navidrome_user = { };
    secrets.navidrome_pass = { };
    secrets.slskd_api_key = { };
    secrets.slskd_slsk_username = { };
    secrets.slskd_slsk_password = { };
    secrets.slskd_web_username = { };
    secrets.slskd_web_password = { };
    # Gemini API key for the model-diffing auditor (~/projects/model-diffing);
    # `diffing run` reads it via GEMINI_API_KEY_FILE=/run/secrets/GEMINI_API_KEY.
    secrets.GEMINI_API_KEY = {
      owner = "iodide";
    };
  };

  system.stateVersion = "25.05";
}
