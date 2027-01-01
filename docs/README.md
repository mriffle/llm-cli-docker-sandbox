# The documentation site

The pages are Markdown ([MyST](https://myst-parser.readthedocs.io/)), built with
Sphinx and the Furo theme. Read the Docs builds them by `../.readthedocs.yaml`.

Build and look at them here, from the top of the repository:

```bash
uv venv .tmp/docs-env && uv pip install --python .tmp/docs-env/bin/python -r docs/requirements.txt
.tmp/docs-env/bin/sphinx-build -W --keep-going -b html docs .tmp/site
python3 -m http.server -d .tmp/site 8000      # http://localhost:8000
```

A warning, a broken link between pages among them, fails the build.

## Commands for both agents

Nobody should have to edit a command before pasting it. Write it once, for Claude Code:

````markdown
```{agent-tabs} bash
claude-sandbox --sandbox-git --dangerously-skip-permissions
```
````

and the page has a tab with the whole command for each agent (`_ext/agent_tabs.py`).

## Figures

`figures/NAME.svg` is put into a page with:

````markdown
```{figure-svg} NAME
The caption.
```
````

It goes into the page itself (`_ext/inline_figure.py`), so that its colours follow the
reader's light or dark setting. For that a figure uses only the colours in
`figures/palette.json`, as their light hex values; the same colours are in
`_static/site.css`. In every figure teal is the sandbox, blue is Docker, purple is
Apptainer, amber is "take care" and red is "blocked". Each has a `<title>` and a `<desc>`,
which a screen reader reads out, and every `id` in it begins with the figure's name.
