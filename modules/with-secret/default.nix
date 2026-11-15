# with-secret: run one command with one sops secret in its environment.
#
#   with-secret NAME -- command [args...]
#
# The user can't decrypt anything: decryption happens in a root-only helper
# that uses tin's host SSH key (already a sops recipient) against the deployed
# secrets file in the store. sudo decides which keys need a password:
#   - agentKeys below: NOPASSWD, so agents can still use them (the Claude Code
#     hook in ~/.claude/hooks/secret-guard.py still asks per use);
#   - every other key (backups, DNS, VPN, service creds): only from the admin
#     account (modules/admin-account) with its sudo password; ${username} has no
#     wheel, so an agent or a compromised user process can't reach them.
# The value never goes to stdout or argv. New or changed secrets need a
# rebuild before with-secret sees them (it reads the deployed copy).
#
# Editing secrets: `secrets-edit` (sops as root with the host key).
#
# Used by: tin.
{ pkgs, config, username, ... }:
let
  # Keys agents use for research runs (2026-10 usage survey). Keep this to API
  # keys whose worst case is a billing problem.
  agentKeys = [
    "ANTHROPIC_API_KEY"
    "OPENAI_API_KEY"
    "GEMINI_API_KEY"
    "ZAI_API_KEY"
    # GLM Coding Plan key for the T3 "Z.ai (GLM)" Claude Code instance, kept
    # apart from ZAI_API_KEY (a Standard pay-as-you-go key).
    "ZAI_CODING_PLAN_KEY"
    "TINKER_API_KEY"
    "openrouter_api_key"
    "huggingface_token"
    "r2_access_key_id"
    "r2_secret_access_key"
    "urlquery_api_key"
    "urlscan_api_key"
    # fal.ai image/video/audio generation (~/shitposts). Worst case: spend
    # the account's credit.
    "FAL_KEY"
    # Cookie file of a throwaway Google account, for yt-dlp YouTube
    # downloads (~/shitposts). Not billing-only: worst case is losing or
    # getting banned that throwaway account, which holds nothing else.
    # Sylvia approved 2026-11-15.
    "youtube_cookies"
    # Vast.ai GPU rentals (modules/vastai). Worst case: spend the account's
    # credit, or destroy rented boxes and their data. Can't reach tin.
    "vastai_api_key"
  ];

  secretsFile = config.sops.defaultSopsFile;
  # Prints tin's host key as an age identity. sops reads it via
  # SOPS_AGE_KEY_CMD (this sops ignores SOPS_AGE_SSH_PRIVATE_KEY_FILE).
  hostAgeKey = pkgs.writeShellScript "tin-host-age-key" ''
    exec ${pkgs.ssh-to-age}/bin/ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key
  '';

  # Root side: print one decrypted value. Takes exactly one argument so the
  # sudoers rules below can match it exactly.
  helper = pkgs.writeShellApplication {
    name = "with-secret-root";
    runtimeInputs = [ pkgs.sops ];
    text = ''
      [[ $# -eq 1 && $1 =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "with-secret-root: bad key name" >&2; exit 64; }
      SOPS_AGE_KEY_CMD=${hostAgeKey} exec sops decrypt --extract "[\"$1\"]" ${secretsFile}
    '';
  };
  helperBin = "${helper}/bin/with-secret-root";

  with-secret = pkgs.writeShellApplication {
    name = "with-secret";
    text = ''
      usage() { echo "usage: with-secret NAME -- command [args...]" >&2; exit 64; }
      [[ $# -ge 3 && $2 == -- ]] || usage
      name=$1
      shift 2
      [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "with-secret: bad key name" >&2; exit 64; }
      # Passwordless keys first; otherwise ask for the password if there's a
      # terminal to ask on.
      if ! val=$(/run/wrappers/bin/sudo -n ${helperBin} "$name" 2>/dev/null); then
        if [[ -t 0 ]] && val=$(/run/wrappers/bin/sudo ${helperBin} "$name"); then
          :
        else
          echo "with-secret: could not get $name (missing key, or it needs the admin account's sudo password)" >&2
          exit 1
        fi
      fi
      export "$name=$val"
      unset val
      exec "$@"
    '';
  };

  secrets-edit = pkgs.writeShellApplication {
    name = "secrets-edit";
    text = ''
      exec /run/wrappers/bin/sudo env SOPS_AGE_KEY_CMD=${hostAgeKey} \
        EDITOR="''${EDITOR:-nvim}" ${pkgs.sops}/bin/sops "''${1:-/home/${username}/nix-config/secrets/secrets.yaml}"
    '';
  };
in
{
  environment.systemPackages = [ with-secret secrets-edit ];

  security.sudo.extraRules = [
    {
      users = [ username ];
      commands = map (k: {
        command = "${helperBin} ${k}";
        options = [ "NOPASSWD" ];
      }) agentKeys;
    }
  ];
}
