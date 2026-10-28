# Real HTTPS names for the tailnet services: photos./music./shelf./board./forecasts./books./app.
# intentiondense.net. Public DNS points these names at tin's TAILNET addresses
# (100.65.236.26 / fd7a:115c:a1e0::635:ec1b), so they only resolve to something
# reachable from inside the tailnet — nothing new is exposed.
#
# Cert: one wildcard (*.intentiondense.net) via ACME DNS-01 against Porkbun's
# API. Wildcard + DNS-01 means (a) no http-01 reachability needed, and (b) the
# CT logs show only "*", not a list of service names.
#
# ⚠ nginx already listens on the PUBLIC NIC for Matrix (modules/matrix), so a
# request to the public IP with SNI "photos.intentiondense.net" would land on
# these vhosts. The allow/deny below is what keeps them tailnet-only — don't
# drop it. (Tailnet traffic arrives on tailscale0 with its 100.x/fd7a: source.)
#
# Secrets (sops, templated into lego's env file):
#   porkbun_api_key, porkbun_secret_api_key — Porkbun → Account → API Access;
#   the domain also needs "API ACCESS" switched on in its Porkbun details page.
#
# Used by: tin.
{ config, ... }:
let
  domain = "intentiondense.net";
  certName = "wildcard.${domain}";

  tailnetOnly = ''
    allow 100.64.0.0/10;
    allow fd7a:115c:a1e0::/48;
    deny all;
  '';

  # name -> { port, extra nginx config for location / }
  services = {
    photos = {
      port = 2283; # Immich
      websockets = true;
      extra = ''
        client_max_body_size 50000M;
        proxy_read_timeout 600s;
        proxy_send_timeout 600s;
      '';
    };
    music = {
      port = 4533; # Navidrome
    };
    shelf = {
      port = 4534; # music-shelf
    };
    board = {
      port = 8791; # agent-board (modules/agent-board)
    };
    forecasts = {
      port = 8799; # forecasts (modules/forecasts)
    };
    app = {
      port = 8796; # personal-app (modules/personal-app)
      extra = ''
        client_max_body_size 200M; # voice-note uploads
      '';
    };
    books = {
      port = 8084; # Calibre-Web (modules/books)
      extra = ''
        client_max_body_size 500M; # ebook uploads from the web UI
      '';
    };
  };

  mkVhost = _: svc: {
    forceSSL = true;
    useACMEHost = certName;
    extraConfig = tailnetOnly;
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString svc.port}";
      proxyWebsockets = svc.websockets or false;
      extraConfig = svc.extra or "";
    };
  };
in
{
  security.acme.certs.${certName} = {
    domain = "*.${domain}";
    dnsProvider = "porkbun";
    environmentFile = config.sops.templates."acme-porkbun-env".path;
    group = config.services.nginx.group;
  };

  sops.secrets.porkbun_api_key = { };
  sops.secrets.porkbun_secret_api_key = { };
  sops.templates."acme-porkbun-env".content = ''
    PORKBUN_API_KEY=${config.sops.placeholder.porkbun_api_key}
    PORKBUN_SECRET_API_KEY=${config.sops.placeholder.porkbun_secret_api_key}
  '';

  services.nginx.virtualHosts = builtins.listToAttrs (
    map (name: {
      name = "${name}.${domain}";
      value = mkVhost name services.${name};
    }) (builtins.attrNames services)
  );
}
