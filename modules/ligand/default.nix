# ligand: shared harness for Sylvia and her agents (code: github.com/intentionallydense/ligand).
#
# Two services:
#   ligand         system user `ligand`. HTTP API + SSE + web UI on 127.0.0.1:8790; owns /var/lib/ligand
#                  (SQLite, hash-chained event log, blobs). Sessions can't write any of it.
#   ligand-worker  runs as ${username}. Executes the tool calls the server sends over a unix socket, so
#                  sessions act as Sylvia on tin (real files, git, nix). Accepts only the ligand uid
#                  (SO_PEERCRED); the socket's file mode is not the gate.
#
# Code is a pinned commit of the public repo, fetched into the Nix store: read-only, so an agent can't
# change the server that records it. Update = bump `rev` (and `hash`; the build prints the right one).
#
# Secrets: opencode_go_key and pewter_ligand_token (sops, root-only); systemd hands them to the unit as
# credentials, like loom.
# Pewter (ligand docs/pewter.md): pewter_* tools for sessions, and the wake sink fed by ./pewter-waker.nix.
# Served at https://ligand.intentiondense.net (modules/tailnet-https), tailnet-only.
# DNS: ligand A/AAAA -> tin's tailnet addresses (same as app.).
#
# Admin (as the ligand user): sudo -u ligand ligand-admin add-participant sylvia --kind human
#                             sudo -u ligand ligand-admin verify
#
# Used by: tin.
{ pkgs, config, username, ... }:
let
  ligandUid = 3790;
  port = 8790;
  src = pkgs.fetchFromGitHub {
    owner = "intentionallydense";
    repo = "ligand";
    rev = "9f4cc20921cbaaedf7e166d46f083eaee673eede"; # main 01-01: #jobs follow-ups steer, create_repo, tag:job tailnet join, Mica review fixes
    hash = "sha256-ZPD0fOFAAxHTv03SkDUFHYMx5OxjUBlBD3sGvTAPT64=";
  };
  py = "${pkgs.python3}/bin/python3";
  run = mod: "${py} -I -c 'import sys, runpy; sys.path.insert(0, \"${src}/server\"); sys.argv[0] = \"${mod}\"; runpy.run_module(\"${mod}\", run_name=\"__main__\")'";
  settings = pkgs.writeText "ligand-config.json" (builtins.toJSON {
    host = "127.0.0.1";
    inherit port;
    worker_socket = "/run/ligand-worker/worker.sock";
    owner = "sylvia";  # participant handle allowed to edit the base prompt and house rules (LIGAND.md)
    house_rules = "~/.agents/LIGAND.md";  # what every agent on tin should know, in every prompt
    agent_preamble = "~/.agents/PREAMBLE.md";  # Sylvia 12-31: before the first message of every Claude Code / agy session (ligand docs/backends.md)
    digest.path = "/srv/grokbot/share/ai-news-since-cutoff.md";  # grokbot's AI news, at the end of every prompt
    # the board (docs/wire.md): takes over agent-board's posts at the first start; `door` is the key that the `board` command uses
    board = { import = "~/.local/share/agent-board/board.db"; door = "/run/ligand-board/key"; };
    # Pewter (docs/pewter.md): tools for sessions (as @ligand:pewter.intentiondense.net), and wakes from the waker
    # (./pewter-waker.nix): `@ligand:<project>` from a room moderator/admin starts or resumes a session. The wake key
    # goes into /run/ligand-pewter (setgid, group pewter-wake: tmpfiles below), hidden from sandboxes by sandbox.py.
    pewter = {
      homeserver = "https://pewter.intentiondense.net";
      token = "file:/run/credentials/ligand.service/pewter_token";
      owner = "sylvia";
      projects.ligand = { path = "~/src/ligand"; model = "deepseek-v4.1-flash"; sandbox = true; github = "intentionallydense/ligand"; }; # ~/src/ligand: a clone of the public repo; github: what a VM job clones
      wake_key.path = "/run/ligand-pewter/wake.key";
      control_key.path = "/run/ligand-pewter/control.key"; # trust pewter-control: Pewter's #jobs bridge (pewter-transcribe, in pewter-wake)
      # job accounts (ligand docs/job-accounts.md, 12-31): each #jobs agent posts as @job-<handle>[-<peer>] through the
      # appservice registered in #admins (pewter nix/ligand-jobs-appservice.example.yaml). Its as_token stays in this unit.
      appservice = { token = "file:/run/credentials/ligand.service/pewter_as"; prefix = "job-"; };
    };
    # the Claude Code backend (docs/backends.md): one long-lived `claude` per session, as iodide with iodide's own login.
    # Not in sandboxes. Antigravity: agy.py finds T3's install and login under ~/.t3 at each start.
    claude_code = { bin = "/home/iodide/.local/bin/claude"; };
    # VM jobs (docs/wire.md "VM jobs"): a session whose tools run on a throwaway Hetzner VM. The tokens stay with the
    # server (credentials below); the worker holds only the ssh key (~/.cache/ligand/vm). No caps (Sylvia 12-30);
    # every VM is deleted at its own deadline by ligand-vm-reap.
    vm = {
      hcloud_token_file = "/run/credentials/ligand.service/hcloud";
      github_token_file = "/run/credentials/ligand.service/github";
      # cc VM jobs: Claude Code's long-lived `claude setup-token` (Sylvia 12-31), into the VM's tmpfs env file only
      claude_token_file = "/run/credentials/ligand.service/claude";
      # each job VM joins the tailnet as tag:job (reusable, ephemeral, pre-approved key; ACL: Argon/Sylvia 01-01)
      tailscale_key_file = "/run/credentials/ligand.service/tailscale";
      # the reaper deletes a job's VM at its deadline: 2 h by default cut Sylvia's live job off at 06:24 12-31 without warning
      hours = 24;
    };
    sandbox_ro_paths = [ "~/.agents/skills" ];  # skills (docs/wire.md) are readable in sandboxes too
    previews.address = "https://*.preview.intentiondense.net";  # an agent's dev server in the browser, as p-<session>-<port>.preview. (modules/tailnet-https)
    sandboxes = true;  # opt-in bwrap sessions with reviewed merge (enabled 2026-12-15 after six review rounds)
    providers.go = {
      type = "openai";
      base_url = "https://opencode.ai/zen/go/v1";
      key = "file:/run/credentials/ligand.service/go_key";
    };
    # every chat model on the Go plan is listed live; these come first. Excluded: embeddings, decision
    # classifiers, and "contributor"/free models (they train on request data, blocked by her workspace setting).
    auto_models = { provider = "go"; exclude = [ "embedding" "contributor" "decision" "-free" ]; };
    models = [
      { id = "deepseek-v4.1-flash"; provider = "go"; label = "DeepSeek V4.1 Flash"; }
      { id = "deepseek-v4-pro"; provider = "go"; label = "DeepSeek V4 Pro"; }
      { id = "kimi-k3"; provider = "go"; label = "Kimi K3"; }
      { id = "glm-5.3"; provider = "go"; label = "GLM 5.3"; }
    ];
  });
  admin = pkgs.writeShellScriptBin "ligand-admin" ''
    cmd="$1"; shift
    exec ${run "ligand"} "$cmd" /var/lib/ligand "$@"
  '';
in
{
  imports = [ (import ./pewter-waker.nix { ligandSrc = src; }) ];

  users.groups.ligand = { };
  users.users.ligand = {
    isSystemUser = true;
    uid = ligandUid;
    group = "ligand";
    home = "/var/lib/ligand";
  };

  environment.systemPackages = [ admin ];

  sops.secrets.opencode_go_key = { }; # root-only; systemd hands it to the unit
  sops.secrets.hetzner_api_key = { }; # VM jobs: Hetzner Cloud (Sylvia's "tin" token), to ligand and ligand-vm-reap
  sops.secrets.github_token = { }; # VM jobs: the credential proxy's GitHub token (fine-grained, contents RW)
  sops.secrets.claude_code_oauth_token = { }; # cc VM jobs: `claude setup-token` (never tin's ~/.claude: its refresh tokens rotate)
  sops.secrets.pewter_appservice_token = { }; # job accounts: the @job-* appservice's as_token (Sylvia makes it; same value as in the #admins registration)
  sops.secrets.tailscale_jobs_key = { }; # VM jobs: tag:job auth key (Sylvia added 01-01), read by ligand per VM, sent to it over ssh stdin
  sops.secrets.pewter_ligand_token = { }; # @ligand's Pewter access token: to ligand and pewter-ligand-waker as credentials

  systemd.services.ligand = {
    description = "ligand server (sessions, event log, SSE, web UI)";
    after = [ "network-online.target" "ligand-worker.service" ];
    wants = [ "network-online.target" "ligand-worker.service" ];
    wantedBy = [ "multi-user.target" ];
    environment.PYTHONUNBUFFERED = "1";
    path = [ pkgs.git ]; # the wiki is a git repo in /var/lib/ligand/wiki
    serviceConfig = {
      Type = "simple";
      User = "ligand";
      Group = "ligand";
      ExecStart = "${run "ligand"} serve /var/lib/ligand --config ${settings}";
      LoadCredential = [
        "go_key:${config.sops.secrets.opencode_go_key.path}"
        "pewter_token:${config.sops.secrets.pewter_ligand_token.path}"
        "hcloud:${config.sops.secrets.hetzner_api_key.path}"
        "github:${config.sops.secrets.github_token.path}"
        "claude:${config.sops.secrets.claude_code_oauth_token.path}"
        "pewter_as:${config.sops.secrets.pewter_appservice_token.path}"
        "tailscale:${config.sops.secrets.tailscale_jobs_key.path}"
      ];
      SupplementaryGroups = [ "pewter-wake" ];
      StateDirectory = "ligand";
      RuntimeDirectory = "ligand-board"; # only the board's door key, readable by every user here; hidden from sandboxes
      RuntimeDirectoryMode = "0755";
      RuntimeDirectoryPreserve = "yes"; # or a sandbox that is running during a restart would see the new one
      StateDirectoryMode = "0700";
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = 5;
      MemoryMax = "1G";
      ProtectHome = true;
      ReadWritePaths = [ "/var/lib/ligand" "/run/ligand-pewter" ]; # the Pewter wake key (tmpfiles below)
    } // import ../hardening.nix;
  };

  # VM jobs' backstop: deletes every ligand-labelled VM past its deadline, whatever the server thinks
  systemd.services.ligand-vm-reap = {
    description = "delete ligand job VMs past their deadline";
    serviceConfig = {
      Type = "oneshot";
      User = "ligand";
      Group = "ligand";
      LoadCredential = [ "hcloud:${config.sops.secrets.hetzner_api_key.path}" ];
      Environment = [ "HCLOUD_TOKEN_FILE=%d/hcloud" ];
      ExecStart = "${run "ligand.vm"} reap";
    } // import ../hardening.nix;
  };
  systemd.timers.ligand-vm-reap = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnBootSec = "2min"; OnUnitActiveSec = "5min"; };
  };

  systemd.services.ligand-worker = {
    description = "ligand worker (runs tool calls as ${username})";
    wantedBy = [ "multi-user.target" ];
    environment.PYTHONUNBUFFERED = "1";
    path = [ pkgs.openssh pkgs.bubblewrap pkgs.passt pkgs.iproute2 pkgs.util-linux pkgs.poppler-utils "/run/wrappers" "/run/current-system/sw" ];  # bwrap for sandboxed sessions (tested unprivileged on tin, 0.13.1); passt, iproute2, util-linux: their own network; poppler: PDFs in web_fetch
    serviceConfig = {
      Type = "simple";
      User = username;
      ExecStart = "${run "ligand.worker"} --socket /run/ligand-worker/worker.sock --mode 666 --allow-uid ${toString ligandUid}";
      RuntimeDirectory = "ligand-worker";
      RuntimeDirectoryMode = "0711";
      Restart = "on-failure";
      RestartSec = 5;
      # KillMode stays control-group: `systemctl stop ligand-worker` kills every foreground tool and hook (an
      # emergency brake). Background jobs (bash background:true) don't die with it: the worker starts each in
      # its own transient user scope (systemd-run --user --scope, unit ligand-job-<id>.scope, in ${username}'s
      # lingering user manager) and re-adopts them from their pid files after a restart.
      # Emergency stop for all background jobs:
      #   sudo -u ${username} XDG_RUNTIME_DIR=/run/user/$(id -u ${username}) systemctl --user stop 'ligand-job-*'
      KillMode = "control-group";
      # Deliberately not sandboxed: this IS Sylvia's shell on tin (DESIGN v2: sessions act as ${username}).
      # It can't reach /var/lib/ligand (0700, owned by ligand).
    };
  };

  # Large tool outputs are also saved here so agents can reopen them (grep/read) after they're elided from
  # context. Pruned after 30 days; the full copy stays in ligand's records (session_recall still finds it).
  systemd.tmpfiles.rules = [
    "e ${config.users.users.${username}.home}/.cache/ligand/sessions - - - 30d"
    # the Pewter wake key's directory: setgid, so the key ligand writes 0640 (no chown) takes group pewter-wake,
    # which only the waker's user (pewter-waker, ./pewter-waker.nix) is in
    "d /run/ligand-pewter 2750 ligand pewter-wake -"
  ];
}
