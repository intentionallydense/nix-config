"""Command sink for tin's pewter-ligand-waker: passes only what ligand acts on to ligand-pewter-wake.

The waker hands @ligand every wake (plain mentions and DMs too). Ligand's endpoint answers each `events` entry without
`projects` with a logged refusal ("unknown project"), and an `events` entry for a message that is also in `ligand` with a
second verdict. So: keep every `ligand` entry (spawns), keep `events` entries that carry `projects` (thread follow-ups) and
aren't already in `ligand`; if nothing is left, exit 0 without calling ligand. Everything else goes through unchanged.

  argv: python3 -I pewter-wake-filter.py LIGAND_PEWTER_WAKE [--url=... --key=...] TEXT   (TEXT is the waker's, never read)
"""
import json
import subprocess
import sys

MAX_JOB = 1_000_000


def main(argv):
    if len(argv) < 3:
        print("pewter-wake-filter: usage: filter LIGAND_PEWTER_WAKE [ARGS...] TEXT", file=sys.stderr)
        return 1
    raw = sys.stdin.buffer.read(MAX_JOB + 1)
    if len(raw) > MAX_JOB:
        print("pewter-wake-filter: job over 1 MB", file=sys.stderr)
        return 1
    try:
        job = json.loads(raw)
    except ValueError:
        print("pewter-wake-filter: job isn't JSON", file=sys.stderr)
        return 1
    if not isinstance(job, dict):
        return 1
    ligand = [e for e in job.get("ligand") or [] if isinstance(e, dict)]
    spawned = {e.get("event_id") for e in ligand}
    events = [e for e in job.get("events") or []
              if isinstance(e, dict) and e.get("projects") and e.get("event_id") not in spawned]
    if not ligand and not events:
        return 0
    job["ligand"], job["events"] = ligand, events
    try:
        r = subprocess.run(argv[1:], input=json.dumps(job).encode(), timeout=175)
    except (OSError, subprocess.TimeoutExpired) as e:
        print(f"pewter-wake-filter: {e}", file=sys.stderr)
        return 1
    return r.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv))
