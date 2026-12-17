"""Pass grokbot's reading suggestions to personal-app for the user to vet.

Usage: reading-import SUGGESTIONS_DIR STATE_DIR API_URL

grokbot writes SUGGESTIONS_DIR/<anything>.json, as many as it likes:
    {"articles": [{"url": "https://...", "why": "one line"}, ...]}

Everything in those files is untrusted. This only takes https URLs and a short
plain-text note and hands them to personal-app's /api/suggestions. Nothing
gets fetched there: the user sees the URL as text and decides, and only an
accepted one is fetched. No title, HTML or other fields are passed on. There's
no count limit (personal-app caps the queue at 5000); entries that don't
validate are skipped one by one and logged.

A file is handled again whenever its content changes (STATE_DIR/seen.json keeps a
hash per file name); re-sending a URL is a no-op, and a dismissed one stays
dismissed. If personal-app can't be reached, the file is retried next run.
"""

import errno
import hashlib
import json
import os
import re
import stat
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlsplit

NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.json$")
MAX_FILE = 1024 * 1024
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


def parse(name: str, data: bytes) -> list[dict]:
    if len(data) > MAX_FILE:
        raise ValueError("file too large")
    items = json.loads(data).get("articles")
    if not isinstance(items, list):
        raise ValueError("need an articles list")
    out = []
    for n, i in enumerate(items):
        try:
            if not isinstance(i, dict):
                raise ValueError("not an object")
            out.append({"url": clean_url(i.get("url")), "note": clean_why(i.get("why"))})
        except ValueError as e:
            print(f"reading-import: {name}: skipping entry {n}: {e}", flush=True)
    return out


def post(api: str, item: dict) -> int:
    body = json.dumps({"url": item["url"], "via": "grokbot", "note": item["note"] or None}).encode()
    req = urllib.request.Request(api, data=body, method="POST",
                                 headers={"Content-Type": "application/json", "X-Personal-App": "1"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.status


def main() -> None:
    src, state, api = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
    done_file = state / "seen.json"  # name -> sha256 of the content last handled
    done = json.loads(done_file.read_text()) if done_file.exists() else {}
    for path in sorted(src.iterdir()):
        if not NAME.match(path.name):
            continue
        try:
            st_link = path.lstat()
        except OSError:
            continue
        if not stat.S_ISREG(st_link.st_mode):
            continue
        if time.time() - st_link.st_mtime < 120:  # grokbot may still be writing it
            continue
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
            with os.fdopen(fd, "rb") as fh:
                if not stat.S_ISREG(os.fstat(fh.fileno()).st_mode):
                    continue
                os.set_blocking(fh.fileno(), True)
                data = fh.read(MAX_FILE + 1)
        except OSError as e:
            if e.errno in (errno.ELOOP, errno.ENXIO):
                continue
            print(f"reading-import: can't read {path.name}: {e}", flush=True)
            continue
        digest = hashlib.sha256(data).hexdigest()
        if done.get(path.name) == digest:
            continue
        try:
            items = parse(path.name, data)
        except (ValueError, AttributeError) as e:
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
        done[path.name] = digest
        done_file.write_text(json.dumps(done, indent=1) + "\n")


if __name__ == "__main__":
    main()
