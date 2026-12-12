#!/usr/bin/env python3
"""Generate mobile-friendly, self-contained HTML versions of reading/*.md guides.

Usage: python3 lab/scripts/build-reading-html.py
Reads:  reading/*.md   (Day-*-Reading*.md)
Writes: reading/<name>.html   (same basename, embedded CSS, no external assets)
"""

import html
import pathlib
import re

from markdown_it import MarkdownIt

ROOT = pathlib.Path(__file__).resolve().parents[2]
READING = ROOT / "reading"

CSS = """
:root {
  --bg: #ffffff; --fg: #1f2328; --muted: #59636e; --accent: #0969da;
  --code-bg: #f6f8fa; --border: #d1d9e0; --card: #f6f8fa; --ok: #1a7f37;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #0d1117; --fg: #e6edf3; --muted: #9198a1; --accent: #58a6ff;
    --code-bg: #161b22; --border: #3d444d; --card: #161b22; --ok: #3fb950;
  }
}
* { box-sizing: border-box; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0 auto; max-width: 48rem; padding: 1.25rem 1.1rem 4rem;
  background: var(--bg); color: var(--fg);
  font: 17px/1.65 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
  overflow-wrap: break-word;
}
header.top {
  border-bottom: 2px solid var(--border); padding-bottom: .75rem; margin-bottom: 1.25rem;
}
header.top .app { font-size: .8rem; color: var(--muted); letter-spacing: .08em; text-transform: uppercase; }
header.top h1 { font-size: 1.15rem; margin: .2rem 0 .35rem; color: var(--accent); }
header.top .meta { font-size: .78rem; color: var(--muted); }
h1,h2,h3,h4 { line-height: 1.3; margin-top: 1.6em; }
h1 { font-size: 1.5rem; } h2 { font-size: 1.3rem; border-bottom: 1px solid var(--border); padding-bottom: .3rem; }
h3 { font-size: 1.1rem; } h4 { font-size: 1rem; }
a { color: var(--accent); text-decoration: none; }
a:hover { text-decoration: underline; }
code { background: var(--code-bg); border: 1px solid var(--border); border-radius: 6px; padding: .1em .35em; font-size: .88em; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
pre { background: var(--code-bg); border: 1px solid var(--border); border-radius: 10px; padding: .8rem .9rem; overflow-x: auto; -webkit-overflow-scrolling: touch; }
pre code { background: none; border: 0; padding: 0; font-size: .78rem; line-height: 1.5; display: block; white-space: pre; }
blockquote { margin: 1rem 0; padding: .6rem 1rem; border-left: 4px solid var(--accent); background: var(--card); border-radius: 0 8px 8px 0; color: var(--fg); }
blockquote p { margin: .25em 0; }
table { border-collapse: collapse; width: 100%; font-size: .88rem; margin: 1rem 0; }
.table-wrap { overflow-x: auto; -webkit-overflow-scrolling: touch; margin: 1rem 0; }
.table-wrap table { margin: 0; min-width: 100%; }
th, td { border: 1px solid var(--border); padding: .4rem .6rem; text-align: left; vertical-align: top; }
th { background: var(--code-bg); }
tr:nth-child(even) td { background: color-mix(in srgb, var(--code-bg) 45%, transparent); }
ul, ol { padding-left: 1.4rem; }
li { margin: .2rem 0; }
hr { border: 0; border-top: 1px solid var(--border); margin: 1.5rem 0; }
.badge { display: inline-block; background: var(--accent); color: var(--bg); border-radius: 999px; padding: .15em .7em; font-size: .72rem; font-weight: 700; letter-spacing: .05em; }
@media print { body { max-width: none; font-size: 11pt; } pre { overflow: visible; } .no-print { display: none; } }
footer { margin-top: 2.5rem; border-top: 1px solid var(--border); padding-top: .8rem; font-size: .78rem; color: var(--muted); }
"""

PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<style>{css}</style>
</head>
<body>
<header class="top no-print">
  <div class="app">DevSecOps · Day {day} Guide {ver}</div>
  <h1>{title}</h1>
  <div class="meta">DevSecOps · commute reading · offline-friendly</div>
</header>
<main>
{body}
</main>
<footer class="no-print">Generated from <code>reading/{src}</code> — edit the .md, not this file.</footer>
</body>
</html>
"""

def convert(md_path: pathlib.Path) -> pathlib.Path:
    text = md_path.read_text(encoding="utf-8")
    md = MarkdownIt("gfm-like", {"html": True, "linkify": False})
    body = md.render(text)
    # wrap tables for horizontal scrolling on phones
    body = re.sub(r"<table>.*?</table>", lambda m: '<div class="table-wrap">' + m.group(0) + "</div>", body, flags=re.S)
    # title: first markdown heading, fallback to filename
    m = re.search(r"^#\s+(.+)$", text, flags=re.M)
    raw_title = re.sub(r"[#*`]", "", m.group(1)).strip() if m else md_path.stem
    title = html.escape(raw_title)
    dm = re.match(r"Day-(\d+)-Reading(?:-(v\d+))?", md_path.stem)
    day, ver = (dm.group(1), f"· {dm.group(2).upper()}" if dm and dm.group(2) else "") if dm else ("?", "")
    out = md_path.with_suffix(".html")
    out.write_text(PAGE.format(title=title, css=CSS, day=day, ver=ver, body=body, src=md_path.name), encoding="utf-8")
    return out

def main() -> None:
    md_files = sorted(READING.glob("Day-*-Reading*.md"))
    for f in md_files:
        out = convert(f)
        print(f"✓ {f.name}  →  {out.name}  ({out.stat().st_size // 1024} KB)")

if __name__ == "__main__":
    main()
