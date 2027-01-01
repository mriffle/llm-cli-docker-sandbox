"""A figure from docs/figures, put into the page itself.

    ```{figure-svg} hero
    The caption.
    ```

An SVG shown with <img> keeps its own colours whatever the reader chose. In the
page, its colours can be the page's: each colour of the palette becomes a CSS
variable, set for light and for dark in _static/site.css, and the file stays an
ordinary SVG that GitHub shows too.
"""
import json
import re
from pathlib import Path

from docutils import nodes
from docutils.parsers.rst import Directive

FIGURES = Path(__file__).resolve().parent.parent / "figures"
PALETTE = {
    light.upper(): "fig-" + name
    for name, (light, _dark, _use) in json.loads((FIGURES / "palette.json").read_text()).items()
}


def with_variables(svg):
    def swap(match):
        name = PALETTE.get(match.group(0).upper())
        if name is None:
            raise ValueError(f"{match.group(0)} is not in docs/figures/palette.json")
        return f"var(--{name})"

    return re.sub(r"#[0-9A-Fa-f]{6}\b", swap, svg)


class InlineFigure(Directive):
    required_arguments = 1
    has_content = True

    def run(self):
        name = self.arguments[0]
        path = FIGURES / f"{name}.svg"
        self.state.document.settings.record_dependencies.add(str(path))
        if not path.is_file():
            raise self.error(f"no such figure: {path.name}")
        svg = re.sub(r"<\?xml.*?\?>|<!--.*?-->", "", path.read_text(encoding="utf-8"), flags=re.S).strip()
        try:
            svg = with_variables(svg)
        except ValueError as err:
            raise self.error(f"{path.name}: {err}") from err
        # <title> would show as a tooltip over the whole figure.
        title = re.search(r"<title[^>]*>(.*?)</title>", svg, re.S).group(1)
        desc = re.search(r"<desc[^>]*>(.*?)</desc>", svg, re.S).group(1)
        svg = re.sub(r"<title[^>]*>.*?</title>|<desc[^>]*>.*?</desc>", "", svg, flags=re.S)
        svg = re.sub(r'\s(role|aria-[a-z]+)="[^"]*"', "", svg.split(">", 1)[0]) + ">" + svg.split(">", 1)[1]
        label = re.sub(r"\s+", " ", f"{title.strip().rstrip('.')}. {desc.strip()}").replace('"', "&quot;")
        svg = svg.replace("<svg ", f'<svg role="img" aria-label="{label}" ', 1)
        figure = nodes.container(classes=["fig", f"fig-{name}"])
        figure += nodes.raw("", svg, format="html")
        if self.content:
            caption = nodes.container(classes=["fig-caption"])
            self.state.nested_parse(self.content, self.content_offset, caption)
            figure += caption
        return [figure]


def setup(app):
    app.add_directive("figure-svg", InlineFigure)
    return {"parallel_read_safe": True, "parallel_write_safe": True}
