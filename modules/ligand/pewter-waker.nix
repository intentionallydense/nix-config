# pewter-ligand-waker: the Pewter waker (pewter repo, server/waker) for the @ligand account only. It syncs as
# @ligand:pewter.intentiondense.net and hands each wake to ligand's command sink, ligand-pewter-wake (ligand
# docs/pewter.md, "Wake sink"), which POSTs it to http://127.0.0.1:8790/api/pewter/wake with the wake key.
# `@ligand:<project>` from a moderator/admin starts or resumes a ligand session; ligand re-checks everything itself.
#
# Key handover (Mica-approved): ligand writes /run/ligand-pewter/wake.key 0640 into a setgid directory (2750,
# ligand:pewter-wake); this unit's user is in pewter-wake, so it can read the key and nothing else of ligand's.
# Token: the same sops secret as ligand's (pewter_ligand_token), handed over as a credential.
# pewter-wake-filter.py drops what ligand would only refuse (plain mentions/DMs, duplicate follow-ups).
#
# Imported by ./default.nix (needs its `src` for bin/ligand-pewter-wake).
{ ligandSrc }:
{ pkgs, config, ... }:
let
  pewterSrc = pkgs.fetchFromGitHub {
    owner = "intentionallydense";
    repo = "pewter";
    rev = "cf057960dbc9690f4d7c872b6d72f74808762c5d"; # Mica 12-31: @job-* appservice guards, held follow-up pings, CLI rename/archive, people-only root wakes under mentions
    hash = "sha256-YBeMRsXKMwxS8iaQKNx5w/qcAxyzzZUsh3/4psQPouw=";
  };
  py = "${pkgs.python3}/bin/python3";
  host = "pewter.intentiondense.net";
  cred = "/run/credentials/pewter-ligand-waker.service";
  waker = pkgs.writeText "pewter-ligand-waker.json" (builtins.toJSON {
    homeserver = "http://127.0.0.1:6167"; # Continuwuity directly (modules/pewter), as pewter-transcribe
    state_file = "/var/lib/pewter-ligand-waker/waker-state.json";
    humans = [ "@sylvia:${host}" ]; # fallback; #directory's identity state wins
    directory_room = "#directory:${host}";
    agents."@ligand:${host}" = {
      token_file = "${cred}/pewter_token";
      default_wake = "mentions";
      sink = {
        type = "command";
        timeout = 180; # a VM job start waits for its VM (~45-90 s)
        argv = [
          py "-I" "${./pewter-wake-filter.py}"
          py "-I" "${ligandSrc}/server/bin/ligand-pewter-wake"
          "--url=http://127.0.0.1:8790"
          "--key=/run/ligand-pewter/wake.key"
        ];
      };
    };
  });
in
{
  users.groups.pewter-wake = { };
  users.users.pewter-waker = {
    isSystemUser = true;
    group = "pewter-wake";
  };

  systemd.services.pewter-ligand-waker = {
    description = "Pewter waker for @ligand (wakes ligand sessions on @ligand:<project>)";
    after = [ "network.target" "continuwuity.service" "ligand.service" ];
    wantedBy = [ "multi-user.target" ];
    environment.PYTHONUNBUFFERED = "1";
    serviceConfig = {
      Type = "simple";
      User = "pewter-waker";
      Group = "pewter-wake";
      ExecStart = "${py} -I -c 'import sys, runpy; sys.path.insert(0, \"${pewterSrc}/server\"); sys.argv = [\"waker\", \"${waker}\"]; runpy.run_module(\"waker\", run_name=\"__main__\")'";
      LoadCredential = "pewter_token:${config.sops.secrets.pewter_ligand_token.path}";
      StateDirectory = "pewter-ligand-waker";
      StateDirectoryMode = "0700";
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = 10;
      MemoryMax = "256M";
      ProtectHome = true;
      ReadWritePaths = [ "/var/lib/pewter-ligand-waker" ];
    } // import ../hardening.nix;
  };
}
