# Documentation

- `guides/` and `monitor.md`: the guides. CI runs their commands and compares the output.
- `reference/`: the overview pages of the API reference. The rest comes from the comments in the source.
- `site.json`: which pages the site has, and in which order.
- `frame/`: a copy of the frame that all CirclePost sites share. Do not edit it; `frame/SOURCE` names the commit of the repository `CirclePost` it came from.
- `identity/`, `images/`: the banner, the icon and the pictures.

## Look at the site

You need Swift 6.4, Python 3.12, curl, jq and OpenSSL 3, and a commit to build from.

```bash
python3 -m venv /tmp/docs-venv
/tmp/docs-venv/bin/pip install --require-hashes --only-binary=:all: -r docs/frame/requirements.txt
PATH=/tmp/docs-venv/bin:$PATH docs/build.sh /tmp/docs/CirclePost-Server
python3 -m http.server 8000 --directory /tmp/docs
```

Then open `http://localhost:8000/CirclePost-Server/`.

## Write a guide

Start the file with `<!-- description: … -->`, one sentence for the start page, and add it to `site.json` and to the list in the README. Put the expected output into a `text` block right after the commands. `frame/run-guides.py` says how to run something in the background and how to leave a block out.
