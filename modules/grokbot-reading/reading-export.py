"""Copy the personal-app reading list into grokbot's share, read-only.

Usage: reading-export ARTICLES_DIR OUT_DIR README

Writes OUT_DIR/reading-list.json (one entry per article, newest first),
OUT_DIR/text/<id>.md (the extracted text, where there is one) and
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


def write(path: Path, text: str) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text)
    os.replace(tmp, path)


def main() -> None:
    src, out, readme = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
    (out / "text").mkdir(exist_ok=True)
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
    write(out / "README.md", readme.read_text())
    for f in (out / "text").iterdir():
        if f.name not in keep:
            f.unlink()
    print(f"reading-export: {len(items)} articles, {len(keep)} with text")


if __name__ == "__main__":
    main()
