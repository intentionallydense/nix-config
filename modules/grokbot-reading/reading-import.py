"""Pass grokbot's reading suggestions to personal-app for the user to vet.

Usage: reading-import SUGGESTIONS_DIR STATE_DIR API_URL

grokbot writes SUGGESTIONS_DIR/YYYY-MM-DD.json:
    {"articles": [{"url": "https://...", "why": "one line"}, ...]}

Everything in those files is untrusted. This only takes https URLs and a short
plain-text note, at most MAX_PER_FILE per file, and hands them to
personal-app's /api/suggestions. Nothing gets fetched there: the user sees
the URL as text and decides, and only an accepted one is fetched. No title,
HTML or other fields are passed on. Each file is handled once (names go in STATE_DIR/done); a file
that fails validation is skipped whole and logged. If personal-app can't be
reached, the file is tried again on the next run (re-adding a URL is a no-op).
"""

import json
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlsplit

NAME = re.compile(r"^\d{4}-\d{2}-\d{2}\.json$")
MAX_FILE = 64 * 1024
MAX_PER_FILE = 10
MAX_URL = 2000
MAX_WHY = 300
CONTROL = re.compile(r"[\x00-\x1f\x7f-\x9f  ​-‏‪-‮⁦-⁩]")


def clean_url(url) -> str:
    if not isinstance(url, str) or len(url) > MAX_URL or CONTROL.search(url):
        raise ValueError("bad url")
    u = urlsplit(url.strip())
    if u.scheme != "https" or not u.hostname or u.username or u.password or u.port not in (None, 443):
        raise ValueError(f"not a plain https URL: {url[:100]!r}")
    return url.strip()


def clean_why(why) -> str:
    if not isinstance(why, str):
        return ""
    return " ".join(CONTROL.sub(" ", why).split())[:MAX_WHY]


def parse(path: Path) -> list[dict]:
    data = path.read_bytes()
    if len(data) > MAX_FILE:
        raise ValueError("file too large")
    items = json.loads(data).get("articles")
    if not isinstance(items, list) or len(items) > MAX_PER_FILE:
        raise ValueError(f"need an articles list of at most {MAX_PER_FILE}")
    return [{"url": clean_url(i.get("url")), "note": clean_why(i.get("why"))}
            for i in items if isinstance(i, dict)]


def post(api: str, item: dict) -> int:
    body = json.dumps({"url": item["url"], "via": "grokbot", "note": item["note"] or None}).encode()
    req = urllib.request.Request(api, data=body, method="POST",
                                 headers={"Content-Type": "application/json", "X-Personal-App": "1"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.status


def main() -> None:
    src, state, api = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
    done_file = state / "done"
    done = set(done_file.read_text().split()) if done_file.exists() else set()
    for path in sorted(src.iterdir()):
        if not NAME.match(path.name) or path.name in done or not path.is_file():
            continue
        if time.time() - path.stat().st_mtime < 120:  # grokbot may still be writing it
            continue
        try:
            items = parse(path)
        except (OSError, ValueError, AttributeError) as e:
            print(f"reading-import: skipping {path.name}: {e}", flush=True)
        else:
            retry = False
            for item in items:
                try:
                    status = post(api, item)
                    print(f"reading-import: {path.name}: {status} {item['url'][:120]}", flush=True)
                except urllib.error.HTTPError as e:  # personal-app refused this one: don't retry
                    print(f"reading-import: {path.name}: refused {item['url'][:120]}: {e.code}", flush=True)
                except OSError as e:  # personal-app unreachable: try the file again next run
                    print(f"reading-import: {path.name}: will retry, {e}", flush=True)
                    retry = True
                    break
            if retry:
                continue
        done.add(path.name)
        done_file.write_text("\n".join(sorted(done)) + "\n")


if __name__ == "__main__":
    main()
