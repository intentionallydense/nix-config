"""Copy the personal-app reading list into grokbot's share, read-only.

Usage: reading-export ARTICLES_DIR SUGGESTIONS_JSON OUT_DIR README

Writes OUT_DIR/reading-list.json (one entry per article, newest first),
OUT_DIR/text/<id>.md (the extracted text, where there is one),
OUT_DIR/suggestions.json (what became of each grokbot suggestion) and
OUT_DIR/README.md. Audio, source HTML and playback positions stay on tin.
Text files for articles that are gone get removed.
"""

import json
import os
import re
import sys
from pathlib import Path

ARTICLE_ID = re.compile(r"^[0-9a-f]{16}$")
FIELDS = ["id", "url", "title", "author", "site", "published", "description",
          "saved_at", "status", "words", "minutes", "read", "archived", "progress"]
SUGGESTED_FIELDS = ["id", "url", "via", "note", "saved_at", "read", "archived", "progress"]
DECISION_FIELDS = ["id", "url", "note", "suggested_at", "status", "decided_at"]


def write(path: Path, text: str) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text)
    # The share's default ACL would leave this group-writable; grokbot reads only.
    os.chmod(tmp, 0o640)
    os.replace(tmp, path)


def main() -> None:
    src, sugg, out, readme = (Path(a) for a in sys.argv[1:5])
    (out / "text").mkdir(exist_ok=True)
    os.chmod(out / "text", 0o750)  # no setgid: RestrictSUIDSGID refuses it, and the unit runs with the group anyway
    items, keep = [], set()
    for d in sorted(src.iterdir()):
        if not ARTICLE_ID.match(d.name) or not (d / "meta.json").is_file():
            continue
        try:
            meta = json.loads((d / "meta.json").read_text())
        except (OSError, ValueError):
            continue
        if meta.get("via"):
            # Suggested by grokbot: send back only what it gave us plus the
            # user's own state. Anything tin fetched for that URL (title, text,
            # errors) stays here, so a suggestion can't be used to make tin
            # fetch something and report it back.
            items.append({k: meta.get(k) for k in SUGGESTED_FIELDS})
            continue
        item = {k: meta.get(k) for k in FIELDS}
        md = d / "article.md"
        if md.is_file():
            write(out / "text" / f"{d.name}.md", md.read_text())
            item["text"] = f"text/{d.name}.md"
            keep.add(f"{d.name}.md")
        items.append(item)
    items.sort(key=lambda i: i.get("saved_at") or "", reverse=True)
    write(out / "reading-list.json", json.dumps({"articles": items}, indent=2, ensure_ascii=False) + "\n")
    decisions = []
    if sugg.is_file():
        decisions = [{k: s.get(k) for k in DECISION_FIELDS} for s in json.loads(sugg.read_text())["items"]]
        decisions.sort(key=lambda s: s.get("suggested_at") or "", reverse=True)
    write(out / "suggestions.json", json.dumps({"suggestions": decisions}, indent=2, ensure_ascii=False) + "\n")
    write(out / "README.md", readme.read_text())
    for f in (out / "text").iterdir():
        if f.name not in keep:
            f.unlink()
    print(f"reading-export: {len(items)} articles, {len(keep)} with text")


if __name__ == "__main__":
    main()
