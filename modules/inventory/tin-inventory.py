"""Write tin's software inventory into grokbot's share for a daily update check.

Usage: tin-inventory CONFIG.json OUT_DIR

Writes OUT_DIR/{README.md,tin.md,tin-packages.tsv}, each atomically (temp file +
rename) so grokbot never reads a half-written file. Versions come from Nix
store path names in the running system's closure plus the user's nix profile;
a few tools installed outside Nix are asked for theirs directly.
"""
import datetime
import json
import os
import pathlib
import platform
import re
import subprocess
import sys
import tempfile

HOME = pathlib.Path.home()

# Store-name suffixes that are outputs or extras, not part of the version.
OUTPUTS = {
    "bin", "dev", "lib", "man", "doc", "info", "out", "debug", "data", "env",
    "modules", "getent", "static", "dist", "py",
}


def run(*cmd):
    try:
        return subprocess.run(
            cmd, capture_output=True, text=True, timeout=60, check=True
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def parse_store_name(name):
    """(pname, version) per Nix's parseDrvName, minus output suffixes."""
    name = re.sub(r"_[a-z]+-completions$", "", name)
    m = re.match(r"^(.+?)-(?=[^a-zA-Z])(.+)$", name)
    if not m or not m.group(2)[0].isdigit():
        return None
    pname, version = m.groups()
    parts = version.split("-")
    while len(parts) > 1 and parts[-1] in OUTPUTS:
        parts.pop()
    return pname, "-".join(parts)


def closure_packages():
    """{pname: {version: set of sources}}; a source is "system" or "profile".

    The user's nix profile is not updated by a system rebuild, so anything
    that is only there stays at whatever version it was installed with.
    """
    roots = [("system", "/run/current-system")]
    if (HOME / ".nix-profile").exists():
        roots.append(("profile", str(HOME / ".nix-profile")))
    pkgs = {}
    for source, root in roots:
        for p in run("nix-store", "--query", "--requisites", root).splitlines():
            parsed = parse_store_name(p.split("-", 1)[1] if "-" in p else p)
            if parsed:
                pkgs.setdefault(parsed[0], {}).setdefault(parsed[1], set()).add(source)
    return pkgs


def key_versions(pkgs, item):
    """Versions for a key entry: its pname, or every pname matching `match`."""
    if "match" in item:
        names = [n for n in pkgs if re.search(item["match"], n)]
    else:
        names = [item["pname"]]
    return sorted({v for n in names for v in pkgs.get(n, {})})


def outside_nix():
    """Tools in ~ that Nix doesn't manage: (name, version, how it updates)."""
    found = []
    for tool, note in [("claude", "self-updates"), ("codex", "self-updates")]:
        exe = HOME / ".local/bin" / tool
        if exe.exists():
            out = run(str(exe), "--version")
            m = re.search(r"\d+\.\d+[\w.\-]*", out)
            found.append((tool, m.group(0) if m else "unknown", note))
    t3 = HOME / ".t3/runtime/versions"
    if t3.is_dir():
        versions = sorted(d.name for d in t3.iterdir() if d.is_dir())
        if versions:
            found.append(("t3code", versions[-1], "self-updates"))
    uv = HOME / ".local/share/uv/tools"
    if uv.is_dir():
        for tool in sorted(uv.iterdir()):
            for info in tool.glob("lib/python*/site-packages/*.dist-info"):
                dist, _, version = info.name[: -len(".dist-info")].partition("-")
                if dist.replace("_", "-").lower() == tool.name.lower():
                    found.append((tool.name, version, "uv tool"))
    return found


def write_atomic(path, text):
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.chmod(tmp, 0o640)
    os.replace(tmp, path)


def main():
    config = json.loads(pathlib.Path(sys.argv[1]).read_text())
    out = pathlib.Path(sys.argv[2])
    out.mkdir(exist_ok=True)

    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    nixos = json.loads(run("nixos-version", "--json") or "{}")
    booted = os.path.realpath("/run/booted-system/kernel")
    current = os.path.realpath("/run/current-system/kernel")
    reboot_note = "" if booted == current else (
        " (a newer kernel is installed; it takes effect at the next reboot)"
    )
    pkgs = closure_packages()

    lines = [
        "# tin software inventory",
        "",
        f"Generated {now} from the running system. See README.md for the format.",
        "",
        f"- NixOS {nixos.get('nixosVersion', 'unknown')}, nixpkgs revision "
        f"`{nixos.get('nixpkgsRevision', 'unknown')}`",
        f"- Running kernel: Linux {platform.release()}{reboot_note}",
        "",
        "## Key software",
        "",
        "| package | version | exposure | role |",
        "|---|---|---|---|",
    ]
    for item in config["key"]:
        versions = ", ".join(key_versions(pkgs, item)) or "not found"
        lines.append(
            f"| {item['pname']} | {versions} | {item['exposure']} | {item['role']} |"
        )
    lines += [
        "",
        "## Installed outside Nix",
        "",
        "| tool | version | updates via |",
        "|---|---|---|",
    ]
    lines += [f"| {n} | {v} | {how} |" for n, v, how in outside_nix()]
    lines += [
        "",
        "## Local code (no upstream to check)",
        "",
        ", ".join(config["local"]),
        "",
        f"The full package list ({len(pkgs)} packages) is in tin-packages.tsv.",
        "",
    ]

    tsv = ["package\tversions\tprofile-only versions"]
    for p, versions in sorted(pkgs.items()):
        profile_only = sorted(v for v, src in versions.items() if src == {"profile"})
        tsv.append(f"{p}\t{', '.join(sorted(versions))}\t{', '.join(profile_only)}")

    write_atomic(out / "README.md", config["readme"])
    write_atomic(out / "tin.md", "\n".join(lines))
    write_atomic(out / "tin-packages.tsv", "\n".join(tsv) + "\n")


if __name__ == "__main__":
    main()
