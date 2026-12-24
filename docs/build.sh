#!/usr/bin/env bash
# Runs the guides and builds the checked site: docs/build.sh SITE
# SITE must be new. Needs a clean checkout and the tools named in docs/README.md.
set -euo pipefail
cd "$(dirname "$0")/.."
site="$1"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

python3 docs/frame/frame.py
# The options page has to name every option of the command, and no other.
diff <(grep -oE 'argument\("[a-z-]+"\)' server/Sources/circle-provider/main.swift | cut -d'"' -f2 | sort -u) \
     <(grep -oE '^\| `--[a-z-]+' docs/guides/options.md | cut -c6- | sort -u)
# The other guides use the server that the quick start builds.
guides=(docs/guides/quick-start.md)
for guide in docs/guides/*.md docs/monitor.md; do
  [ "$guide" = "${guides[0]}" ] || guides+=("$guide")
done
python3 docs/frame/run-guides.py --out "$work/runs.json" "${guides[@]}"
python3 docs/frame/guides.py docs/site.json --out "$site" --runs "$work/runs.json"
graphs=()
for package in server monitor; do
  log="$(swift package --package-path "$package" dump-symbol-graph --minimum-access-level public 2>&1)" || { echo "$log"; exit 1; }
  graphs+=("$(sed -n 's/^Files written to //p' <<<"$log" | tail -1)")
done
python3 docs/frame/docc.py docs/site.json --site "$site" --graphs "${graphs[@]}"
python3 docs/frame/check.py "$site" /CirclePost-Server/
