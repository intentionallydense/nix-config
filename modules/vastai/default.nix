# vastai: the Vast.ai CLI, wired to with-secret so agents can rent GPU boxes.
#
#   with-secret vastai_api_key -- vastai search offers 'gpu_name=H100_SXM num_gpus=1'
#   with-secret vastai_api_key -- vastai create instance <offer> --image ... --ssh --direct
#   with-secret vastai_api_key -- vastai destroy instance <id> -y
#
# The wrapper maps with-secret's `vastai_api_key` onto the VAST_API_KEY the CLI
# reads, and drops the lowercase copy so child processes don't inherit it twice.
# There is deliberately no key file in ~/.config/vastai: without with-secret the
# CLI has no key, so every use goes through the secret-guard prompt.
#
# When stdout isn't a terminal (agents), output passes through a filter that
# masks secret-looking fields: `create instance --raw` returns
# instance_api_key, `show instance(s) --raw` can echo jupyter_token and the
# -e NAME=value pairs given to --env, and `show api-key(s)` prints keys. At a
# terminal, output is untouched so confirmation prompts still work.
#
# Self-update is off (VASTAI_NO_UPDATE_CHECK); bump the package with nixpkgs.
#
# Used by: tin.
{ pkgs, ... }:
let
  redact = pkgs.writeText "vastai-redact.sed" ''
    s/("[A-Za-z_]*(api_key|apikey|token|secret|password|passwd)[A-Za-z_]*"[[:space:]]*:[[:space:]]*")[^"]*"/\1REDACTED"/Ig
    s/(-e[[:space:]]+[A-Za-z_]*(KEY|TOKEN|SECRET|PASS)[A-Za-z_]*=)[^[:space:]"']*/\1REDACTED/Ig
  '';

  vastai = pkgs.writeShellApplication {
    name = "vastai";
    runtimeInputs = [ pkgs.gnused ];
    text = ''
      if [[ -n "''${vastai_api_key:-}" ]]; then
        export VAST_API_KEY="$vastai_api_key"
      fi
      unset vastai_api_key
      export VASTAI_NO_UPDATE_CHECK=1
      if [[ -t 1 ]]; then
        exec ${pkgs.vastai}/bin/vastai "$@"
      fi
      ${pkgs.vastai}/bin/vastai "$@" | sed -E -u -f ${redact}
    '';
  };
in
{
  environment.systemPackages = [ vastai ];
}
