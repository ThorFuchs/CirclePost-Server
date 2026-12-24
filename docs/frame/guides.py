#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build the site of one repository from its Markdown guides.

    python3 frame/guides.py docs/site.json --out SITE [--runs runs.json]

docs/site.json names the pages; the guides stay readable on GitHub. Links
between guides become links between pages, and links to other files lead to the
repository at the commit that is built. runs.json comes from run-guides.py and
says on which platform the commands of a guide ran. With "single" in place of
"groups", the site is that one page. Needs markdown-it-py, as
pinned in requirements.txt.
"""
import argparse
import html
import json
from pathlib import Path
import posixpath
import re
import shutil
import subprocess
import sys

from markdown_it import MarkdownIt

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import frame  # noqa: E402

H = html.escape
LABELS = {"bash": "Terminal", "text": "Output"}
DESCRIPTION = re.compile(r"\A<!-- description: (.+?) -->\n")


def slug(title):
    """The anchor that GitHub gives a heading."""
    return re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-")


class Guide:
    def __init__(self, root, path):
        self.path, self.name = path, Path(path).stem
        text = (root / path).read_text(encoding="utf-8")
        found = DESCRIPTION.match(text)
        assert found, f"{path} needs a description in its first line"
        self.description = found[1]
        # GitHub hides comments; here they would show up as text.
        self.text = re.sub(r"^<!-- .*? -->\n", "", text, flags=re.M | re.S)
        self.title = re.search(r"^# (.+)$", self.text, re.M)[1]
        self.address = f"guides/{self.name}/"


class Site:
    def __init__(self, config, root, out, runs):
        self.config, self.root, self.out, self.runs = config, root, out, runs
        self.commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
        self.part = config["part"]
        self.repository = frame.BY_ID[self.part]["repository"]
        self.single = Guide(root, config["single"]) if "single" in config else None
        if self.single:
            self.single.address = ""
        self.groups = [] if self.single else [(g["title"], [Guide(root, p) for p in g["pages"]]) for g in config["groups"]]
        self.by_path = {g.path: g for _, guides in self.groups for g in guides} or {self.single.path: self.single}
        if runs:
            assert runs["commit"] == self.commit, "runs.json belongs to another commit"

    def link(self, guide, target, up, image=False):
        if re.match(r"https?://|#", target):
            return target
        address, _, fragment = target.partition("#")
        path = posixpath.normpath(posixpath.join(posixpath.dirname(guide.path), address))
        file = self.root / path
        assert file.exists() and not path.startswith(".."), f"{guide.path}: {target} does not exist"
        fragment = f"#{fragment}" if fragment else ""
        if image:
            copy = self.out / "images" / file.name
            copy.parent.mkdir(exist_ok=True)
            shutil.copy(file, copy)
            return f"{up}images/{file.name}"
        if path in self.by_path:
            return up + self.by_path[path].address + fragment
        return f'{self.repository}/{"tree" if file.is_dir() else "blob"}/{self.commit}/{path}{fragment}'

    def render(self, guide, up):
        md = MarkdownIt("commonmark", {"html": False}).enable("table")
        tokens, sections, panels = md.parse(guide.text), [], 0

        def fence(tokens, i, options, env):
            nonlocal panels
            token = tokens[i]
            panels += 1
            if not token.info:
                return f'<div class="panel"><pre class="diagram" tabindex="0" aria-label="Diagram"><code>{H(token.content.rstrip())}</code></pre></div>\n'
            label = LABELS.get(token.info, token.info)
            copy = (f'<button class="copy" type="button" data-copy="code-{panels}" hidden aria-label="Copy these commands">Copy</button>' if token.info == "bash" else "")
            return (f'<div class="panel"><header><span>{H(label)}</span>{copy}</header>'
                    f'<pre tabindex="0" aria-label="{H(label)}" id="code-{panels}"><code>{H(token.content.rstrip())}</code></pre></div>\n')

        md.renderer.rules["fence"] = fence
        md.renderer.rules["table_open"] = lambda *a: '<div class="table-scroll" tabindex="0" role="region" aria-label="Table"><table class="facts-table">\n'
        md.renderer.rules["table_close"] = lambda *a: "</table></div>\n"
        for i, token in enumerate(tokens):
            if token.type == "heading_open" and token.tag != "h1":
                title = "".join(c.content for c in tokens[i + 1].children)
                token.attrSet("id", slug(title))
                if token.tag == "h2":
                    sections.append((slug(title), title))
            for child in token.children or []:
                if child.type == "link_open":
                    child.attrSet("href", self.link(guide, child.attrGet("href"), up))
                elif child.type == "image":
                    child.attrSet("src", self.link(guide, child.attrGet("src"), up, image=True))
        return md.renderer.render(tokens, md.options, {}), sections

    def note(self, guide):
        if "```bash" not in guide.text:
            return ""
        run = self.runs and self.runs["guides"].get(guide.path)
        if not run:
            return '<p class="note">The commands on this page were not run for this build.</p>'
        text = f'CI ran the commands on this page with this commit on {H(self.runs["platform"])} and compared the output. “…” stands for text that differs in every run.'
        if run["notRun"]:
            text += " Not run: " + H("; ".join(run["notRun"])) + "."
        return f'<p class="note">{text}</p>'

    def navigation(self, current, up):
        parts = []
        for title, guides in self.groups:
            parts.append(f"<h2>{H(title)}</h2><ul>")
            for guide in guides:
                mark = ' aria-current="page"' if guide is current else ""
                parts.append(f'<li><a href="{up}{guide.address}"{mark}>{H(guide.title)}</a></li>')
            parts.append("</ul>")
        if self.config.get("references"):
            parts.append("<h2>Reference</h2><ul>" + "".join(f'<li><a href="{up}{H(r["address"])}">{H(r["name"])}</a></li>' for r in self.config["references"]) + "</ul>")
        return "".join(parts)

    def page(self, title, description, root, body):
        return f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{H(title)}</title>
<meta name="description" content="{H(description)}">
<meta name="color-scheme" content="light dark">
<link rel="icon" href="{root}icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="{root}site.css">
<script src="{root}site.js" defer></script>
</head>
<body>
{frame.header(self.part, root)}
{frame.preview(self.part, self.commit, self.config.get("notice", ""))}
<main id="main">
{body}
</main>
{frame.footer(self.part, self.commit)}
</body>
</html>
'''

    def start(self):
        config, bands = self.config, []
        for title, guides in self.groups:
            bands.append((title, [(g.address, g.title, g.description) for g in guides]))
        if config.get("references"):
            bands.append(("Reference", [(r["address"], r["name"], r["description"]) for r in config["references"]]))
        actions = "".join(f'<a class="button{" primary" if i == 0 else ""}" href="{H(a["address"])}">{H(a["title"])}</a>' for i, a in enumerate(config["actions"]))
        body = f'''<section class="hero"><div class="wrap">
  <p class="eyebrow">{H(config["eyebrow"])}</p>
  <h1>{H(config["title"])}</h1>
  <p class="lead">{H(config["lead"])}</p>
  <div class="actions">{actions}</div>
</div></section>
'''
        for i, (title, cards) in enumerate(bands):
            items = "".join(f'<li class="card"><h3><a href="{H(a)}">{H(t)}</a></h3><p>{H(d)}</p></li>' for a, t, d in cards)
            body += f'<section class="band{"" if i % 2 else " alt"}" aria-labelledby="{slug(title)}"><div class="wrap"><h2 id="{slug(title)}">{H(title)}</h2><ul class="grid">{items}</ul></div></section>\n'
        items = "".join(f"<li>{H(x)}</li>" for x in config["open"])
        body += f'<section class="band{"" if len(bands) % 2 else " alt"}" aria-labelledby="open"><div class="wrap"><h2 id="open">What is open</h2><ul class="plain">{items}</ul></div></section>'
        return body

    def build(self):
        config, base = self.config, self.config["base"]
        self.out.mkdir(parents=True)
        if not self.single:
            (self.out / "index.html").write_text(self.page(config["title"], config["lead"], "./", self.start()), encoding="utf-8")
        for guide in self.by_path.values():
            up = "./" if self.single else "../../"
            body, sections = self.render(guide, up)
            contents = "".join(f'<li><a href="#{H(a)}">{H(t)}</a></li>' for a, t in sections)
            contents = f'<nav class="contents" aria-label="On this page"><ul>{contents}</ul></nav>' if len(sections) > 2 else ""
            # The contents stand below the title and its first paragraph.
            split = body.index("</p>") + 4
            target = self.out / guide.address / "index.html"
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(self.page(guide.title if self.single else f'{guide.title} · {config["title"]}', guide.description, up,
                                        f'<div class="wrap guide{" single" if self.single else ""}"><article>{body[:split]}{contents}{body[split:]}{self.note(guide)}'
                                        f'<p class="note"><a href="{H(self.repository)}/blob/{self.commit}/{H(guide.path)}">Source of this page</a></p></article>'
                                        + ("" if self.single else f'<nav class="side" aria-label="Pages">{self.navigation(guide, up)}</nav>') + "</div>"), encoding="utf-8")
        # GitHub Pages shows this page at any depth, so its addresses are absolute.
        (self.out / "404.html").write_text(self.page("Page not found", "Page not found", base,
                                                     f'<div class="wrap page"><h1>Page not found</h1><div class="actions"><a class="button primary" href="{base}">Start page</a></div></div>'), encoding="utf-8")
        for name in ("site.css", "site.js", "icon.svg"):
            shutil.copy(HERE / name, self.out / name)
        (self.out / "build-info.json").write_text(json.dumps({"part": self.part, "edition": config["edition"], "commit": self.commit,
                                                              "platforms": [self.runs["platform"]] if self.runs else [], "open": config["openShort"]}, indent=2) + "\n", encoding="utf-8")
        (self.out / ".nojekyll").touch()
        print(f"built {len(self.by_path) + (1 if self.single else 2)} pages in {self.out}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("config", type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--runs", type=Path)
    args = parser.parse_args()
    root = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], cwd=args.config.resolve().parent, text=True).strip())
    Site(json.loads(args.config.read_text(encoding="utf-8")), root, args.out.resolve(),
         json.loads(args.runs.read_text()) if args.runs else None).build()


if __name__ == "__main__":
    main()
