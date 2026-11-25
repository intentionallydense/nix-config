# loom: branching-text weaving with a base model (code, weaves, seeds and
# sources in ~/projects/loom; loomd.py). One server behind the web UI, the
# loom.py CLI and the loom_* MCP tools the agents use, so people and agents
# work on the same trees.
#
# Served at https://app.intentiondense.net/loom/, a path on the tailnet-only
# app. vhost in modules/tailnet-https. There's no app login: the tailnet is the
# auth boundary, and the server refuses cross-site posts. Agents on tin reach
# it directly at http://127.0.0.1:8794.
#
# It holds the ACS Infra API key (sops: ACS_API_KEY), passed as a systemd
# credential, so nothing that talks to it needs the key. Worst case for that
# key is spending its token budget.
#
# Runs as the user because the weaves live in the user's project directory,
# next to the code agents edit. It stores text fetched from the web (sources/)
# but only slices and serves it; it never parses or executes it.
#
# DNS: none of its own (it rides on app.).
#
# Used by: tin.
{ pkgs, config, username, ... }:
let
  dir = "/home/${username}/projects/loom";
in
{
  sops.secrets.ACS_API_KEY = { }; # root-only; systemd hands it to the unit

  systemd.services.loom = {
    description = "loom server (web UI and API for weaving a base model)";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    environment.PYTHONUNBUFFERED = "1";
    serviceConfig = {
      Type = "simple";
      User = username;
      ExecStart = "${pkgs.python3}/bin/python3 -I ${dir}/loomd.py --host 127.0.0.1 --port 8794";
      LoadCredential = "acs_api_key:${config.sops.secrets.ACS_API_KEY.path}";
      Restart = "on-failure";
      RestartSec = 10;
      # /home is an empty tmpfs apart from the project (read-only) and the
      # three directories the server writes.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ dir ];
      BindPaths = [ "${dir}/weaves" "${dir}/seeds" "${dir}/sources" ];
    } // import ../hardening.nix;
  };
}
