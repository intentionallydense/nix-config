# Real HTTPS names for the tailnet services: photos./music./books./jellyfin./arr./app./ligand.
# intentiondense.net, plus app.intentiondense.net/{board,forecasts,loom,shelf,moments}/ (appMounts).
# Public DNS points these names at tin's TAILNET addresses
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

  # personal-app has no login, so without this any program on tin could ask it for
  # the Health data or the voice notes. (The smaller services under the same name
  # don't get it: the agents on tin use those.)
  notTin = ''
    deny 100.65.236.26;
    deny fd7a:115c:a1e0::635:ec1b;
  '' + tailnetOnly;
  # What tin's own helpers may still send it: they can post here, not read.
  fromTin = {
    "= /api/suggestions" = postOnly; # modules/grokbot-reading
    "= /api/notify" = postOnly; # usage-report's alerts
  };
  postOnly = {
    proxyPass = services.app.upstream;
    extraConfig = ''
      limit_except POST {
        ${notTin}
      }
    '';
  };

  # name -> { port or upstream, extra nginx config for location / }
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
    app = {
      upstream = "http://unix:/run/personal-app.sock"; # personal-app (modules/personal-app)
      extra = notTin + ''
        client_max_body_size 200M; # voice-note uploads
      '';
    };
    ligand = {
      port = 8790; # ligand (modules/ligand); SSE streams need no buffering and long reads
      extra = ''
        proxy_buffering off;
        proxy_read_timeout 1h;
        client_max_body_size 20M;
      '';
    };
    books = {
      port = 8084; # Calibre-Web (modules/books)
      extra = ''
        client_max_body_size 500M; # ebook uploads from the web UI
      '';
    };
    jellyfin = {
      port = 8096; # Jellyfin (modules/video)
      websockets = true; # SyncPlay and the dashboard's live updates
      extra = ''
        proxy_buffering off; # streaming
      '';
    };
    # Radarr, Sonarr, Prowlarr and qBittorrent (modules/video), one path each.
    # The three *arrs run with a matching urlbase, so the prefix is passed on;
    # qBittorrent has none, so nginx strips it (the qBittorrent wiki's recipe).
    # One origin for the four: they're all the same admin's tools.
    arr.locations = {
      "= /".return = "302 /radarr/";
      "/radarr" = { proxyPass = "http://127.0.0.1:7878"; proxyWebsockets = true; };
      "/sonarr" = { proxyPass = "http://127.0.0.1:8989"; proxyWebsockets = true; };
      "/prowlarr" = { proxyPass = "http://127.0.0.1:9696"; proxyWebsockets = true; };
      "= /qbittorrent".return = "301 /qbittorrent/";
      "/qbittorrent/" = {
        proxyPass = "http://10.200.200.2:8080/";
        recommendedProxySettings = false; # it wants Host = its own address
        extraConfig = ''
          proxy_http_version 1.1;
          proxy_set_header Host $proxy_host;
          proxy_set_header X-Forwarded-Host $http_host;
          proxy_set_header X-Forwarded-For $remote_addr;
          proxy_cookie_path / "/; Secure";
        '';
      };
    };
  };

  # Smaller services mounted under app.${domain}/<name>/ (since 2026-11-03;
  # they had their own names before). nginx strips the prefix, and each one is
  # started with --base /<name> so its links and redirects carry it (shelf uses
  # relative URLs instead). They share personal-app's origin, so each one's
  # same-origin checks also let the others through: an HTML-injection bug in
  # one reaches all four.
  appMounts = {
    board = 8791; # agent-board (modules/agent-board)
    forecasts = 8799; # forecasts (modules/forecasts)
    loom = 8794; # loom (modules/loom)
    shelf = 4534; # music-shelf (modules/music)
    moments = 4541; # moment-marker (modules/moment-marker)
  };

  mountLocations = builtins.listToAttrs (
    builtins.concatMap (name: [
      {
        name = "= /${name}";
        value.return = "301 /${name}/";
      }
      {
        name = "/${name}/";
        value.proxyPass = "http://127.0.0.1:${toString appMounts.${name}}/";
      }
    ]) (builtins.attrNames appMounts)
  );

  mkVhost = name: svc: {
    forceSSL = true;
    useACMEHost = certName;
    extraConfig = tailnetOnly;
    locations = svc.locations or {
      "/" = {
        proxyPass = svc.upstream or "http://127.0.0.1:${toString svc.port}";
        proxyWebsockets = svc.websockets or false;
        extraConfig = svc.extra or "";
      };
    } // (if name == "app" then mountLocations // fromTin else { });
  };
in
{
  security.acme.certs.${certName} = {
    domain = "*.${domain}";
    dnsProvider = "porkbun";
    environmentFile = config.sops.templates."acme-porkbun-env".path;
    group = config.services.nginx.group;
  };

  security.acme.certs."wildcard.preview.${domain}" = {
    domain = "*.preview.${domain}";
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
  ) // {
    # ligand's previews: what an agent's dev server shows, one name each (p-mossy-tern-5173.preview.${domain}). Ligand itself decides who gets in.
    # DNS: *.preview A/AAAA -> tin's tailnet addresses. A level of its own, so that no other name under ${domain} is touched.
    previews = mkVhost "previews" {
      port = services.ligand.port;
      websockets = true;
      extra = services.ligand.extra;
    } // { useACMEHost = "wildcard.preview.${domain}"; serverName = "~^p-[a-z0-9-]+\\.preview\\.${builtins.replaceStrings [ "." ] [ "\\." ] domain}$"; };
  };
}
