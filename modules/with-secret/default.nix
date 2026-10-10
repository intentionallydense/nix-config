# with-secret: run one command with one sops secret in its environment.
#
#   with-secret NAME -- command [args...]
#
# Decrypts the top-level key NAME from secrets/secrets.yaml with the user's age
# key and execs the command with NAME set. The value never goes to stdout, so
# agents can use a secret without it landing in a transcript. Agents on tin go
# through this instead of calling sops directly (a Claude Code hook enforces
# that); when and whether they may use it is set in ~/.claude/CLAUDE.md.
#
# Used by: tin.
{ pkgs, username, ... }:
let
  secretsFile = "/home/${username}/nix-config/secrets/secrets.yaml";
  with-secret = pkgs.writeShellApplication {
    name = "with-secret";
    runtimeInputs = [ pkgs.sops ];
    text = ''
      usage() { echo "usage: with-secret NAME -- command [args...]" >&2; exit 64; }
      [[ $# -ge 3 && $2 == -- ]] || usage
      name=$1
      shift 2
      [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "with-secret: bad key name" >&2; exit 64; }
      if ! val=$(sops decrypt --extract "[\"$name\"]" ${secretsFile} 2>/dev/null); then
        echo "with-secret: could not decrypt $name (missing key or no age key)" >&2
        exit 1
      fi
      export "$name=$val"
      unset val
      exec "$@"
    '';
  };
in
{
  environment.systemPackages = [ with-secret ];
}
