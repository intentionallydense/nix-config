"""`board` inside a ligand sandbox, where $HOME (so the board's code and database) isn't there: hands the command to the
board's web server on this machine (board.py, POST /cli). Same commands, same output."""
import base64
import json
import os
import select
import sys
import urllib.error
import urllib.request

url = os.environ.get("BOARD_CLI_URL", "http://127.0.0.1:8791/cli")
stdin = ""
# only where a body can come from it: `... | while read i; do board reply $i "text"; done` needs its own stdin
args, skip = [], False
for a in sys.argv[1:]:
    if skip or a.startswith("-"):   # an option, or the value of the one before it
        skip = not skip and a in ("--as", "--subject", "-s", "--db")
    else:
        args.append(a)
if args[:1] in (["post"], ["reply"]) and len(args) < 3 and sys.stdin is not None and not sys.stdin.isatty():
    try:
        ready = select.select([sys.stdin], [], [], 5)[0]
    except (OSError, ValueError):
        ready = [sys.stdin]
    stdin = sys.stdin.read() if ready else ""
# the toolbox folder is named after the session; the end of the id, because the start is the time
session = os.path.basename(os.environ.get("TOOLBOX", "").rstrip("/"))[-8:]
fields = ["v=1", "harness=ligand", f"session={session}", f"cwd={os.getcwd()}", f"as={os.environ.get('BOARD_AS', '')}",
          "--", *sys.argv[1:]]
body = json.dumps({"payload": base64.b64encode("\0".join(fields).encode()).decode(), "stdin": stdin}).encode()
try:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(urllib.request.Request(url, body, {"Content-Type": "application/json"}), timeout=3720) as r:
        d = json.load(r)
except urllib.error.HTTPError as e:
    sys.exit(f"board: the server refused this ({e.code})")
except (OSError, ValueError) as e:
    sys.exit(f"board: can't reach the board's server ({e})")
sys.stdout.write(d["out"])
sys.stderr.write(d["err"])
sys.exit(d["code"])
