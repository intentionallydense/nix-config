# Active health alerts → ntfy (phone push) + healthchecks.io dead-man's-switch.
# Checks live system state every 15 min and pushes a notification when
# something crosses a threshold, plus an "all clear" when it recovers.
#
# Two complementary layers:
#   - ntfy (push FROM tin): disk usage, failed systemd units, HTTP liveness of
#     the serving stack. Catches "tin is up but something on it is broken" —
#     including failed oneshot timers (music-auto-import etc.), which land in
#     `systemctl --failed` and get swept up here with no per-unit hooks.
#     Also memory/swap pressure (/proc/meminfo).
#   - ntfy daily digest (tin-update-check): low-urgency nags — pending reboot
#     (booted kernel/initrd != current), the age of the deployed nixpkgs pin,
#     and open findings a flake bump would fix (from modules/update-status).
#     Sends nothing when there is nothing to report.
#   - healthchecks.io (ping FROM tin, alert from outside): the checker pings a
#     heartbeat URL every run. If tin dies, loses network, or the timer stops
#     firing, the pings stop and healthchecks alerts — the case ntfy-from-tin
#     can never catch.
#
# Deliberately NOT routed through Prometheus/Alertmanager: checking the system
# directly means alerting keeps working even if Prometheus is down, and we get
# full control over the ntfy message. No dashboard stack is needed.
#
# Carbon-era checks dropped for a cloud VPS: SMART (virtual disk, no data) and
# CPU temp (no thermal zones in a Hetzner VM). History: `fleet-final` tag.
#
# The ntfy topic is a sops secret because the nix-config repo is public.
# Used by: tin.
{ pkgs, config, inputs, ... }:
let
  diskThreshold = 85;   # percent
  renotify = 21600;     # re-alert an unchanged problem after this many seconds (6h)
  memAvailMinPct = 10;  # alert when MemAvailable < this % of MemTotal
  swapUsedMaxPct = 50;  # alert when swap used > this % of SwapTotal
  nixpkgsMaxAgeDays = 30; # daily digest flags a deployed nixpkgs pin older than this

  # Locked nixpkgs commit time, baked in at build time (flake input metadata via
  # specialArgs.inputs). This is the pin actually deployed, not whatever the
  # working tree's flake.lock says, and needs no repo access at runtime.
  nixpkgsLastModified = inputs.nixpkgs.lastModified or 0;
  nixpkgsRev = inputs.nixpkgs.shortRev or "unknown";

  # Serving-stack liveness probes: "name|url", checked with a plain curl.
  # Catches hung-but-running services that the failed-units sweep misses
  # (Restart=on-failure keeps them "active" while they flap or wedge).
  # All endpoints are unauthenticated health/root paths on localhost.
  httpChecks = [
    "navidrome|http://localhost:4533/ping"
    "music-shelf|http://localhost:4534/"
    "slskd|http://localhost:5030/"
    "calibre-web|http://localhost:8084/"
    "immich|http://localhost:2283/api/server/ping"
    "synapse|http://localhost:8008/health"
    # mautrix-go appservice health endpoint (unauthenticated; 200 once the bridge is up).
    "mautrix-signal|http://127.0.0.1:${toString config.services.mautrix-signal.settings.appservice.port}/_matrix/mau/ready"
    # swarmwatch's public-copy page (loopback; see modules/swarmwatch). Not /api/state: ~3 s, 170 KB.
    "swarmwatch|http://127.0.0.1:8795/"
  ];

  alertScript = pkgs.writeShellScript "tin-alert-check" ''
    set -uo pipefail

    NTFY_URL="$(cat ${config.sops.secrets.ntfy_alert_url.path})"
    STATE_DIR="/var/lib/tin-alerts"
    mkdir -p "$STATE_DIR"

    problems=()

    # --- disk usage ---
    while read -r use mount; do
      pct="''${use%\%}"
      if [ "$pct" -ge ${toString diskThreshold} ]; then
        problems+=("disk $mount at $use")
      fi
    done < <(df --output=pcent,target -x tmpfs -x devtmpfs -x efivarfs 2>/dev/null | tail -n +2)

    # --- failed systemd units ---
    failed="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | paste -sd, -)"
    if [ -n "$failed" ]; then
      problems+=("failed units: $failed")
    fi

    # --- memory / swap pressure ---
    read -r memtotal memavail swaptotal swapfree < <(awk '
      /^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} /^SwapTotal:/ {st=$2} /^SwapFree:/ {sf=$2}
      END {print t+0, a+0, st+0, sf+0}' /proc/meminfo)
    if [ "$memtotal" -gt 0 ] && [ "$(( memavail * 100 / memtotal ))" -lt ${toString memAvailMinPct} ]; then
      problems+=("memory available $(( memavail * 100 / memtotal ))% (< ${toString memAvailMinPct}%)")
    fi
    if [ "$swaptotal" -gt 0 ] && [ "$(( (swaptotal - swapfree) * 100 / swaptotal ))" -gt ${toString swapUsedMaxPct} ]; then
      problems+=("swap used $(( (swaptotal - swapfree) * 100 / swaptotal ))% (> ${toString swapUsedMaxPct}%)")
    fi

    # --- HTTP liveness of the serving stack ---
    for check in ${toString (map (c: "'${c}'") httpChecks)}; do
      name="''${check%%|*}"
      url="''${check#*|}"
      if ! curl -fsS -m 10 -o /dev/null "$url"; then
        problems+=("$name not responding at $url")
      fi
    done

    # --- notify on change, or re-notify an unchanged problem after the interval ---
    now="$(date +%s)"
    if [ "''${#problems[@]}" -gt 0 ]; then
      cur="$(printf '%s\n' "''${problems[@]}" | sort | sha256sum | awk '{print $1}')"
    else
      cur="ok"
    fi

    laststate=""; lasttime=0
    [ -f "$STATE_DIR/hash" ] && laststate="$(cat "$STATE_DIR/hash")"
    [ -f "$STATE_DIR/time" ] && lasttime="$(cat "$STATE_DIR/time")"

    send() { # $1=title $2=priority $3=tags $4=body
      curl -s -m 10 -H "Title: $1" -H "Priority: $2" -H "Tags: $3" -d "$4" "$NTFY_URL" >/dev/null || true
    }

    if [ "$cur" != "ok" ]; then
      if [ "$cur" != "$laststate" ] || [ "$(( now - lasttime ))" -ge ${toString renotify} ]; then
        send "tin: ''${#problems[@]} issue(s)" "high" "warning" "$(printf '%s\n' "''${problems[@]}")"
        printf '%s' "$cur" > "$STATE_DIR/hash"
        printf '%s' "$now" > "$STATE_DIR/time"
      fi
    else
      if [ -n "$laststate" ] && [ "$laststate" != "ok" ]; then
        send "tin: all clear" "default" "white_check_mark" "All monitored checks are back to normal."
      fi
      printf '%s' "$cur" > "$STATE_DIR/hash"
      printf '%s' "$now" > "$STATE_DIR/time"
    fi

    # heartbeat — tell healthchecks the checker ran (also proves tin is up).
    # Dead-man's-switch: healthchecks alerts when these pings STOP arriving.
    curl -fsS -m 10 "$(cat ${config.sops.secrets.hc_heartbeat_url.path})" >/dev/null || true
  '';

  # Daily low-urgency digest. Silent unless something is worth a nag.
  updateScript = pkgs.writeShellScript "tin-update-check" ''
    set -uo pipefail

    NTFY_URL="$(cat ${config.sops.secrets.ntfy_alert_url.path})"
    STATE_DIR="/var/lib/tin-update-check"
    mkdir -p "$STATE_DIR"

    send() { # $1=title $2=priority $3=tags $4=body
      curl -s -m 10 -H "Title: $1" -H "Priority: $2" -H "Tags: $3" -d "$4" "$NTFY_URL" >/dev/null || true
    }

    items=()
    now="$(date +%s)"

    # --- pending reboot: booted kernel/modules/initrd differ from current system ---
    changed=()
    for f in kernel kernel-modules initrd; do
      if [ "$(readlink -f /run/booted-system/$f)" != "$(readlink -f /run/current-system/$f)" ]; then
        changed+=("$f")
      fi
    done
    if [ "''${#changed[@]}" -gt 0 ]; then
      booted="$(basename "$(dirname "$(readlink -f /run/booted-system/kernel)")")"
      current="$(basename "$(dirname "$(readlink -f /run/current-system/kernel)")")"
      items+=("reboot pending (''${changed[*]} changed): booted ''${booted#*-} -> current ''${current#*-}")
    fi

    # --- age of the deployed nixpkgs pin (baked in at build time) ---
    pinned=${toString nixpkgsLastModified}
    if [ "$pinned" -gt 0 ]; then
      age_days="$(( (now - pinned) / 86400 ))"
      if [ "$age_days" -gt ${toString nixpkgsMaxAgeDays} ]; then
        items+=("nixpkgs pin ${nixpkgsRev} is $age_days days old (> ${toString nixpkgsMaxAgeDays}): nix flake update + rebuild")
      fi
    fi

    # --- open findings a flake bump would fix (modules/update-status) ---
    # That service parses outside data, so take one small number from it and
    # nothing else, and only if it is fresh.
    count_file=/srv/grokbot/share/status/bump-fixes-count
    if [ -f "$count_file" ] && [ ! -L "$count_file" ] \
       && [ "$(( now - $(stat -c %Y "$count_file") ))" -lt 172800 ]; then
      n="$(head -c 8 "$count_file" | tr -d '\n')"
      if [[ "$n" =~ ^[0-9]{1,4}$ ]] && [ "$n" -gt 0 ]; then
        items+=("a flake bump would fix $n open security finding(s): see /srv/grokbot/share/status/summary.md")
      fi
    fi

    [ "''${#items[@]}" -eq 0 ] && { printf '%s' "$now" > "$STATE_DIR/last-ok"; exit 0; }

    # Context line: days since the current system generation was switched to.
    gen="/nix/var/nix/profiles/$(readlink /nix/var/nix/profiles/system)"
    switched="$(stat -c %Y "$gen" 2>/dev/null || echo 0)"
    [ "$switched" -gt 0 ] && items+=("(last system switch $(( (now - switched) / 86400 )) days ago)")

    send "tin: update digest" "default" "arrows_counterclockwise" "$(printf '%s\n' "''${items[@]}")"
    printf '%s' "$now" > "$STATE_DIR/last-sent"
  '';
in
{
  sops.secrets.ntfy_alert_url = {
    owner = "root";
    mode = "0400";
  };
  # healthchecks.io heartbeat ping URL (pinged every run → proves the checker
  # ran AND tin is up). Root-only: the checker runs as root, and anyone who can
  # read it can fake "tin is alive". Kept out of the public repo via sops.
  sops.secrets.hc_heartbeat_url.mode = "0400";

  systemd.services.tin-alert-check = {
    description = "Check tin health and push ntfy alerts on problems";
    # systemctl runs as root (default — no User=).
    path = with pkgs; [ coreutils gawk util-linux systemd curl ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = alertScript;
      StateDirectory = "tin-alerts";
    };
  };

  systemd.timers.tin-alert-check = {
    description = "Run tin health checks every 15 minutes";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "3min";
      OnUnitActiveSec = "15min";
      Persistent = true;
    };
  };

  systemd.services.tin-update-check = {
    description = "Daily digest: pending reboot and nixpkgs pin age (ntfy)";
    path = with pkgs; [ coreutils gawk curl ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = updateScript;
      StateDirectory = "tin-update-check";
    };
  };

  systemd.timers.tin-update-check = {
    description = "Run the tin update digest once a day";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 09:00:00";
      RandomizedDelaySec = "30min";
      Persistent = true;
    };
  };
}
