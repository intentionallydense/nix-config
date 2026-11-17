"""Work out what a flake bump would change on tin, and keep the findings ledger.

Usage: tin-update-status INVENTORY_DIR FINDINGS_DIR STATE_DIR OUT_DIR README
       [--packages FILE.json.br --revision REV]   (offline, for testing)

Two jobs that used to be left to grokbot's prose reports:

1. Bump check. Download the package list of the nixos-unstable channel head
   and compare it, by store name, with what tin's inventory says is installed.
   Result: for each installed package, whether a `nix flake update` today
   would change its version, and to what.
2. Ledger. grokbot (which reads advisories, off-box) writes findings as JSON
   into FINDINGS_DIR. Each (package, advisory) becomes a ledger row that stays
   until tin itself sees it resolved (the package is gone, or every installed
   version is at or past the fixed one) or grokbot closes it with a reason.
   A finding grokbot stops mentioning stays open.

Everything read from FINDINGS_DIR and from the channel is outside data: it is
size-capped, length-capped, stripped of control characters, and only ever
compared and copied into the output tables. Nothing from it is executed.
"""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
import urllib.request

import ijson

CHANNEL = "https://channels.nixos.org/nixos-unstable"
MAX_DOWNLOAD = 100 * 1024 * 1024  # packages.json.br is about 10 MB
MAX_CHANNEL_ENTRIES = 2_000_000
MAX_FILE = 1024 * 1024
MAX_ROWS_PER_FILE = 500
MAX_LEDGER_ROWS = 5000
CACHE_FORMAT = 2  # raise when parse_channel changes, so old caches are redone
SETTLE_SECONDS = 120  # skip findings files still being written

# Same rule as tin-inventory.py, so both sides parse store names alike.
OUTPUTS = {
    "bin", "dev", "lib", "man", "doc", "info", "out", "debug", "data", "env",
    "modules", "getent", "static", "dist", "py",
}
SEVERITIES = {"critical", "high", "medium", "low", "unknown"}
CLAIMS = {"open", "not-affected", "patched"}
OPEN_STATES = ("bump-fixes", "waiting-nixpkgs", "no-fix", "unknown-package")


def parse_store_name(name):
    name = re.sub(r"_[a-z]+-completions$", "", name)
    m = re.match(r"^(.+?)-(?=[^a-zA-Z])(.+)$", name)
    if not m or not m.group(2)[0].isdigit():
        return None
    pname, version = m.groups()
    return pname, base_version(version)


def base_version(version):
    """Drop trailing words that name an output or variant, not a version:
    157.0.8103.50-sandbox -> 157.0.8103.50, 15.2.0-libgcc -> 15.2.0. A word
    followed by numbers stays (14.4.2-unstable-2021-05-09, 2.44-57)."""
    parts = version.split("-")
    while len(parts) > 1 and (parts[-1] in OUTPUTS or parts[-1][:1].isalpha()):
        parts.pop()
    return "-".join(parts)


def unique(items):
    return list(dict.fromkeys(items))


# --- versions ---------------------------------------------------------------

def tokens(version):
    return [int(t) if t.isdigit() else t for t in re.findall(r"\d+|[A-Za-z]+", version)]


def cmp_token(a, b):
    """Nix's compareVersions ordering: pre < (nothing) < letters < numbers."""
    def rank(t):
        if t is None:
            return (1, 0, "")
        if isinstance(t, int):
            return (3, t, "")
        return (0, 0, "") if t == "pre" else (2, 0, t)
    ra, rb = rank(a), rank(b)
    return (ra > rb) - (ra < rb)


def cmp_version(a, b):
    ta, tb = tokens(a), tokens(b)
    for i in range(max(len(ta), len(tb))):
        c = cmp_token(ta[i] if i < len(ta) else None, tb[i] if i < len(tb) else None)
        if c:
            return c
    return 0


def shared_prefix(a, b):
    n = 0
    for x, y in zip(tokens(a), tokens(b)):
        if x != y:
            break
        n += 1
    return n


def closest(version, candidates):
    """The candidate on the same release line as `version` (longest shared
    prefix; the highest of those). None if there are no candidates."""
    if not candidates:
        return None
    best = max(shared_prefix(version, c) for c in candidates)
    line = [c for c in candidates if shared_prefix(version, c) == best]
    top = line[0]
    for c in line[1:]:
        if cmp_version(c, top) > 0:
            top = c
    return top


def fixed_for(version, fixed):
    """Which of an advisory's fixed versions applies to this installed one:
    the lowest on the closest release line (3.5.9 -> 3.5.10, not 4.1.1)."""
    if not fixed:
        return None
    best = max(shared_prefix(version, f) for f in fixed)
    line = [f for f in fixed if shared_prefix(version, f) == best]
    low = line[0]
    for f in line[1:]:
        if cmp_version(f, low) < 0:
            low = f
    return low


# --- inputs -----------------------------------------------------------------

def clean(text, limit):
    if not isinstance(text, str):
        return ""
    text = re.sub(r"[\x00-\x1f\x7f  ]+", " ", text)
    return " ".join(text.split())[:limit]


def read_inventory(inv_dir):
    installed, profile_only = {}, {}
    lines = (inv_dir / "tin-packages.tsv").read_text().splitlines()[1:]
    for line in lines:
        cols = line.split("\t")
        if len(cols) < 2 or not cols[0]:
            continue
        # NixOS config fragments have store names that parse like packages
        # (fc-00-nixos-cache.conf); they are not software.
        versions = unique(base_version(v) for v in cols[1].split(", ")
                          if v and not re.search(r"\.(conf|rules|preset)$", v))
        if not versions:
            continue
        installed[cols[0]] = versions
        if len(cols) > 2 and cols[2]:
            profile_only[cols[0]] = unique(base_version(v) for v in cols[2].split(", "))
    summary = (inv_dir / "tin.md").read_text()
    m = re.search(r"nixpkgs revision `([0-9a-f]{40})`", summary)
    g = re.search(r"^Generated (\S+ \S+ UTC)", summary, re.M)
    # The packages tin.md's "Key software" table names, to pick out of the
    # long list of updates.
    key = set(re.findall(r"^\| ([A-Za-z0-9._+-]+) \| [^|]* \| (?:internet|tailnet|outbound|local|base) \|", summary, re.M))
    return installed, profile_only, (m.group(1) if m else ""), (g.group(1) if g else ""), key


def fetch(url, limit):
    req = urllib.request.Request(url, headers={"User-Agent": "tin-update-status"})
    with urllib.request.urlopen(req, timeout=60) as r:
        if not r.geturl().startswith("https://"):
            raise OSError("redirected off https")
        data = r.read(limit + 1)
    if len(data) > limit:
        raise OSError(f"{url}: larger than {limit} bytes")
    return data


def channel_name(attr, pkg):
    """(pname, version) for one channel entry, in the inventory's naming.

    The entry's own `version` field says where the name splits; guessing from
    the name alone reads python3.14-10der-awtrix-0.3.21 as python3.14 at
    version 10der-awtrix-0.3.21. texlivePackages is skipped: its bare names
    (gmp, zip, ...) are different software from tin's packages of that name.
    """
    name, version = pkg.get("name"), pkg.get("version")
    if not isinstance(name, str) or attr.startswith("texlivePackages."):
        return None
    if isinstance(version, str) and version and name.endswith("-" + version):
        pname = name[: -len(version) - 1]
        if version[0].isdigit() and pname:
            return pname, base_version(version)
        return None
    return parse_store_name(name)


def parse_channel(br_path, wanted):
    """{pname: [versions]} for the wanted store names, streamed (the JSON is
    about 400 MB unpacked, so it is never held in memory)."""
    found = {}
    proc = subprocess.Popen(["brotli", "-dc", str(br_path)], stdout=subprocess.PIPE)
    try:
        for n, (attr, pkg) in enumerate(ijson.kvitems(proc.stdout, "packages")):
            if n > MAX_CHANNEL_ENTRIES:
                raise OSError("channel package list is implausibly long")
            parsed = channel_name(attr, pkg) if isinstance(pkg, dict) else None
            if parsed and parsed[0] in wanted and len(parsed[1]) <= 80:
                found.setdefault(parsed[0], set()).add(parsed[1])
    finally:
        proc.stdout.close()
        if proc.wait() != 0:
            raise OSError("brotli could not unpack the channel package list")
    return {p: sorted(v) for p, v in found.items()}


def channel_state(state_dir, wanted, offline):
    """Channel head versions, from a cache unless the head moved.
    Returns (data, error); data may be an old cache when the fetch failed."""
    cache_path = state_dir / "channel.json"
    cache = json.loads(cache_path.read_text()) if cache_path.exists() else None
    try:
        if offline:
            rev, br = offline[1], pathlib.Path(offline[0])
        else:
            rev = fetch(f"{CHANNEL}/git-revision", 100).decode().strip()
            if not re.fullmatch(r"[0-9a-f]{40}", rev):
                raise OSError("channel git-revision is not a commit hash")
            br = None
        if (cache and cache.get("format") == CACHE_FORMAT and cache["revision"] == rev
                and set(cache["wanted"]) >= set(wanted)):
            return cache, ""
        if br is None:
            br = state_dir / "packages.json.br"
            br.write_bytes(fetch(f"{CHANNEL}/packages.json.br", MAX_DOWNLOAD))
            # The head can move between the two requests; if it did, the
            # next run sorts it out.
            if fetch(f"{CHANNEL}/git-revision", 100).decode().strip() != rev:
                raise OSError("channel head moved during the download")
        data = {
            "format": CACHE_FORMAT,
            "revision": rev,
            "fetched": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
            "wanted": sorted(wanted),
            "versions": parse_channel(br, set(wanted)),
        }
        write_atomic(cache_path, json.dumps(data))
        return data, ""
    except (OSError, ValueError, ijson.JSONError) as e:
        return cache, clean(str(e), 200)


def read_findings(findings_dir, seen):
    """New or changed findings files -> (rows, problems). `seen` maps file
    name to the digest already processed and is updated in place."""
    rows, problems = [], []
    if not findings_dir.is_dir():
        return rows, problems
    for path in sorted(findings_dir.iterdir()):
        name = path.name
        if not re.fullmatch(r"[A-Za-z0-9._-]{1,80}\.json", name) or not path.is_file():
            continue
        st = path.stat()
        if time.time() - st.st_mtime < SETTLE_SECONDS:
            continue
        if st.st_size > MAX_FILE:
            problems.append(f"{name}: larger than 1 MB, skipped")
            continue
        raw = path.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        if seen.get(name) == digest:
            continue
        seen[name] = digest
        try:
            items = json.loads(raw)["findings"]
            if not isinstance(items, list):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            problems.append(f'{name}: not JSON of the form {{"findings": [...]}}, skipped')
            continue
        if len(items) > MAX_ROWS_PER_FILE:
            problems.append(f"{name}: more than {MAX_ROWS_PER_FILE} findings, rest skipped")
        for i, item in enumerate(items[:MAX_ROWS_PER_FILE]):
            row, why = parse_finding(item)
            if row:
                row["file"] = name
                rows.append(row)
            else:
                problems.append(f"{name} #{i + 1}: {why}")
    return rows, problems


def parse_finding(item):
    if not isinstance(item, dict):
        return None, "not an object"
    package = clean(item.get("package"), 120)
    advisory = clean(item.get("advisory"), 120)
    if not re.fullmatch(r"[A-Za-z0-9._+-]+", package):
        return None, "package missing or not a plain package name"
    if not advisory:
        return None, f"{package}: advisory missing"
    fixed = item.get("fixed", [])
    if isinstance(fixed, str):
        fixed = [fixed]
    if not isinstance(fixed, list):
        return None, f"{package}: fixed must be a version or a list of versions"
    fixed = [f for f in (clean(f, 60) for f in fixed[:8]) if f]
    if any(not re.fullmatch(r"\d[A-Za-z0-9._+-]*", f) for f in fixed):
        return None, f"{package}: fixed must be bare version numbers like 2.56.1"
    claim = clean(item.get("state", "open"), 20) or "open"
    if claim not in CLAIMS:
        return None, f"{package}: state must be one of {', '.join(sorted(CLAIMS))}"
    reason = clean(item.get("reason"), 300)
    if claim != "open" and not reason:
        return None, f"{package}: state {claim} needs a reason"
    severity = clean(item.get("severity"), 20).lower()
    url = clean(item.get("url"), 300)
    first = clean(item.get("first_seen"), 10)
    return {
        "package": package,
        "advisory": advisory,
        "fixed": fixed,
        "severity": severity if severity in SEVERITIES else "unknown",
        "url": url if re.fullmatch(r"https://[^\s<>\"'`|]+", url) else "",
        "note": clean(item.get("note"), 300),
        "claim": claim,
        "reason": reason,
        "first_seen": first if re.fullmatch(r"\d{4}-\d\d-\d\d", first) else "",
    }, ""


# --- the two jobs -----------------------------------------------------------

def bump_table(installed, profile_only, channel):
    """[(package, installed version, channel version or "", kind)] for every
    installed version a bump would change or that the channel doesn't list."""
    rows = []
    for pname, versions in sorted(installed.items()):
        there = channel.get(pname, [])
        for v in versions:
            if v in profile_only.get(pname, []):
                rows.append((pname, v, closest(v, there) or "", "profile-only"))
            elif not there:
                rows.append((pname, v, "", "not-in-channel"))
            elif v not in there:
                target = closest(v, there)
                kind = "update" if cmp_version(target, v) > 0 else "differs"
                rows.append((pname, v, target, kind))
    return rows


def judge(row, installed, profile_only, channel):
    """(status, detail) for a ledger row, from what tin can see itself."""
    if row["claim"] != "open":
        return f"closed-{row['claim']}", f"as reported: {row['reason']}"
    pname = row["package"]
    if pname not in installed:
        if row.get("status") in (None, "unknown-package"):
            return "unknown-package", "no package of this name in tin-packages.tsv"
        return "closed-gone", "no longer installed"
    versions = installed[pname]
    if not row["fixed"]:
        return "no-fix", f"installed {', '.join(versions)}; no fixed version named"
    behind = [v for v in versions if cmp_version(v, fixed_for(v, row["fixed"])) < 0]
    if not behind:
        return "closed-fixed", f"installed {', '.join(versions)}"
    stuck = []
    for v in behind:
        need = fixed_for(v, row["fixed"])
        if v in profile_only.get(pname, []):
            stuck.append(f"{v} is in the user's nix profile (a bump does not touch it)")
            continue
        target = closest(v, channel.get(pname, []))
        if target is None or cmp_version(target, need) < 0:
            stuck.append(f"{v} needs {need}, channel has {target or 'no such package'}")
    if stuck:
        return "waiting-nixpkgs", "; ".join(stuck)
    moves = ", ".join(f"{v} -> {closest(v, channel[pname])}" for v in behind)
    return "bump-fixes", moves


def update_ledger(ledger, new_rows, today):
    for row in new_rows:
        key = f"{row['package']}\t{row['advisory']}"
        old = ledger.get(key)
        if old is None:
            if len(ledger) >= MAX_LEDGER_ROWS:
                continue
            old = ledger[key] = {"first_seen": row["first_seen"] or today, "status": None, "since": today}
        for field in ("package", "advisory", "fixed", "severity", "url", "note", "claim", "reason", "file"):
            old[field] = row[field]
        old["last_reported"] = today


def write_atomic(path, text):
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.chmod(tmp, 0o640)
    os.replace(tmp, path)


def tsv(header, rows):
    return "\n".join("\t".join(str(c) for c in r) for r in [header] + rows) + "\n"


def main():
    ap = argparse.ArgumentParser()
    for name in ("inventory", "findings", "state", "out", "readme"):
        ap.add_argument(name, type=pathlib.Path)
    ap.add_argument("--packages")
    ap.add_argument("--revision")
    args = ap.parse_args()
    offline = (args.packages, args.revision) if args.packages else None

    today = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    installed, profile_only, pin, inventory_time, key = read_inventory(args.inventory)

    channel, channel_error = channel_state(args.state, sorted(installed), offline)
    versions = channel["versions"] if channel else {}

    ledger_path = args.state / "ledger.json"
    state = json.loads(ledger_path.read_text()) if ledger_path.exists() else {"rows": {}, "files": {}}
    new_rows, problems = read_findings(args.findings, state["files"])
    update_ledger(state["rows"], new_rows, today)
    for row in state["rows"].values():
        status, detail = judge(row, installed, profile_only, versions)
        if status != row.get("status"):
            row["status"], row["since"] = status, today
        row["detail"] = detail
    write_atomic(ledger_path, json.dumps(state, indent=1, sort_keys=True))

    bumps = bump_table(installed, profile_only, versions) if channel else []
    updates = [b for b in bumps if b[3] == "update"]
    order = {s: i for i, s in enumerate(OPEN_STATES)}
    sev = {s: i for i, s in enumerate(["critical", "high", "medium", "low", "unknown"])}
    rows = sorted(state["rows"].values(), key=lambda r: (
        order.get(r["status"], 9), sev[r["severity"]], r["package"], r["advisory"]))
    open_rows = [r for r in rows if r["status"] in OPEN_STATES]
    closed_rows = sorted((r for r in rows if r["status"] not in OPEN_STATES),
                         key=lambda r: r["since"], reverse=True)
    fixable = [r for r in open_rows if r["status"] == "bump-fixes"]

    def line(r):
        return [r["package"], r["advisory"], r["severity"], r["status"], r["since"],
                ", ".join(r["fixed"]), r["detail"], r["first_seen"], r["last_reported"],
                r["url"], r["note"]]
    header = ["package", "advisory", "severity", "status", "status since", "fixed in",
              "detail", "first seen", "last reported", "url", "note"]

    behind = bool(channel) and pin != channel["revision"]
    s = ["# tin update status", "", f"Written {now} by tin (not by grokbot). See README.md.", ""]
    s.append(f"- Inventory: {inventory_time or 'unknown'}; tin's nixpkgs pin `{pin or 'unknown'}`")
    if channel:
        s.append(f"- nixos-unstable head `{channel['revision']}` (checked {channel['fetched']})")
    if channel_error:
        s.append(f"- **Channel check failed this run** ({channel_error}); "
                 + ("the figures below use the last good copy." if channel else "no bump data."))
    s.append("")
    if not channel:
        s.append("## A flake bump today: unknown (no channel data)")
    elif not behind:
        s.append("## A flake bump today would change nothing: the pin is the channel head")
    else:
        s.append(f"## A flake bump today would fix {len(fixable)} open finding(s) "
                 f"and update {len(updates)} installed package(s)")
        s.append("")
        for r in fixable:
            s.append(f"- {r['severity']}: {r['package']} {r['detail']} ({r['advisory']})")
        named = [f"{p} {v} -> {t}" for p, v, t, _ in updates if p in key]
        if named:
            s += ["", "Key packages it updates: " + ", ".join(named) + "."]
        s += ["", "Every change is in bump.tsv."]
    s += ["", "## Open findings", ""]
    for status in OPEN_STATES:
        group = [r for r in open_rows if r["status"] == status]
        if group:
            s.append(f"- {status}: {len(group)} ("
                     + ", ".join(sorted({r['package'] for r in group})) + ")")
    if not open_rows:
        s.append("None.")
    recent = [r for r in closed_rows if r["since"] == today]
    if recent:
        s += ["", "## Closed today", ""]
        s += [f"- {r['package']} ({r['advisory']}): {r['status']}, {r['detail']}" for r in recent]
    if profile_only:
        s += ["", "## Only in the user's nix profile (a system bump does not update these)", ""]
        s += [f"- {p} {', '.join(v)}" for p, v in sorted(profile_only.items())]
    if problems:
        s += ["", "## Findings files tin could not use", ""]
        s += [f"- {p}" for p in problems[:50]]
    s.append("")

    args.out.mkdir(exist_ok=True)
    write_atomic(args.out / "README.md", args.readme.read_text())
    write_atomic(args.out / "summary.md", "\n".join(s))
    write_atomic(args.out / "bump.tsv", tsv(
        ["package", "installed", "at channel head", "kind"], [list(b) for b in bumps]))
    write_atomic(args.out / "open-findings.tsv", tsv(header, [line(r) for r in open_rows]))
    write_atomic(args.out / "closed-findings.tsv", tsv(header, [line(r) for r in closed_rows]))
    # One number for the ntfy digest (modules/alerts), which reads nothing else.
    write_atomic(args.out / "bump-fixes-count", f"{len(fixable) if behind else 0}\n")
    if channel_error and not channel:
        sys.exit(f"channel check failed: {channel_error}")


if __name__ == "__main__":
    main()
