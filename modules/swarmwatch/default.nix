# swarmwatch: urlquery.net burst detector (code in ~/projects/amaps-swarm/swarmwatch).
#
# One process runs the 15-minute collect/score loop and two read-only pages:
#   :8793 on the tailnet address: the full page;
#   127.0.0.1:8795: a public copy without example URLs, served here as
#     https://swarmwatch.intentiondense.net and embedded in the website's
#     artifacts section (www, on GitHub Pages).
#
# Public exposure is GET on "/" and "/api/state" only. nginx caches each for
# 60 s and rate-limits per client, so traffic doesn't reach the Python server
# or its sqlite db. Everything else returns 404.
#
# DNS: swarmwatch A record -> tin's public IP (no AAAA; tin has no public
# IPv6). Cert: the *.intentiondense.net wildcard from modules/tailnet-https.
#
# Searches go through urlquery's REST API (since 2026-10-18, after their site
# redesign removed the old endpoint). The API key is the urlquery_api_key
# secret, readable by the service user only; the code reads it from the file
# named by UQ_API_KEY_FILE.
#
# Used by: tin.
{ pkgs, config, username, ... }:
let
  domain = "intentiondense.net";
  dir = "/home/${username}/projects/amaps-swarm/swarmwatch";
  upstream = "http://127.0.0.1:8795";

  # Shared with music-shelf and agent-board (same shape: user-run Python web
  # services that only need the network and their own files).
  hardening = import ../hardening.nix;

  cached = ''
    proxy_cache swarmwatch_cache;
    proxy_cache_valid 200 60s;
    proxy_cache_lock on;
    proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
    limit_req zone=swarmwatch_req burst=20 nodelay;
    limit_req_status 429;
    limit_except GET { deny all; }
  '';
in
{
  sops.secrets.urlquery_api_key = {
    owner = username;
    mode = "0400";
    restartUnits = [ "swarmwatch.service" ];
  };

  systemd.services.swarmwatch = {
    description = "swarmwatch: urlquery burst detector and pages";
    after = [ "network-online.target" "tailscaled.service" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      PYTHONUNBUFFERED = "1";
      UQ_API_KEY_FILE = config.sops.secrets.urlquery_api_key.path;
    };
    serviceConfig = {
      Type = "simple";
      User = username;
      WorkingDirectory = dir;
      ExecStart = "${pkgs.python3}/bin/python3 swarmwatch.py run";
      Restart = "on-failure";
      RestartSec = 60;
      # It serves the public internet, so a bug here shouldn't reach the rest
      # of ${username}'s account: /home is an empty tmpfs except the project
      # (read-only) and the three directories it writes.
      ProtectHome = "tmpfs";
      BindReadOnlyPaths = [ "/home/${username}/projects/amaps-swarm" ];
      BindPaths = map (d: "${dir}/${d}") [ "data" "replay" "carriers" ];
    } // hardening;
  };

  services.nginx.appendHttpConfig = ''
    proxy_cache_path /var/cache/nginx/swarmwatch keys_zone=swarmwatch_cache:1m max_size=50m inactive=10m;
    limit_req_zone $binary_remote_addr zone=swarmwatch_req:1m rate=30r/m;
    map $arg_mode $swarmwatch_mode {
      replay replay;
      default live;
    }
  '';

  services.nginx.virtualHosts."swarmwatch.${domain}" = {
    forceSSL = true;
    useACMEHost = "wildcard.${domain}";
    extraConfig = ''
      add_header Content-Security-Policy "frame-ancestors 'self' https://www.${domain}" always;
    '';
    locations."= /" = {
      proxyPass = upstream;
      extraConfig = cached + ''
        proxy_cache_key "index";
      '';
    };
    # Only the two known modes reach the server, so query strings can't fill the cache.
    locations."= /api/state" = {
      proxyPass = "${upstream}/api/state?mode=$swarmwatch_mode";
      extraConfig = cached + ''
        proxy_cache_key "state:$swarmwatch_mode";
      '';
    };
    locations."/".return = "404";
  };
}
