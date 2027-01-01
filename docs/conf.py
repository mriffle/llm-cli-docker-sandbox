"""The documentation site. docs/README.md says how to build it."""
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "_ext"))

project = "LLM Sandbox"
author = "Michael Riffle"
copyright = "Michael Riffle"  # noqa: A001  (Sphinx's name for it)
release = version = (HERE.parent / "VERSION").read_text().strip()

extensions = [
    "myst_parser",
    "sphinx_design",
    "sphinx_copybutton",
    "sphinxext.opengraph",
    "inline_figure",
    "agent_tabs",
]
exclude_patterns = ["_build", "README.md", "requirements.txt", "figures"]

myst_enable_extensions = ["colon_fence", "deflist", "attrs_inline", "attrs_block", "substitution"]
myst_heading_anchors = 3
RAW = "https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main"
REPO = "https://github.com/mriffle/llm-cli-docker-sandbox"

html_theme = "furo"
html_title = "LLM Sandbox"
html_static_path = ["_static"]
html_css_files = ["site.css"]
html_favicon = "_static/favicon.svg"
html_copy_source = False
html_show_sourcelink = False
html_baseurl = os.environ.get("READTHEDOCS_CANONICAL_URL", "")
html_theme_options = {
    "light_logo": "logo-light.svg",
    "dark_logo": "logo-dark.svg",
    "source_repository": REPO,
    "source_branch": "main",
    "source_directory": "docs/",
    "footer_icons": [],
    "light_css_variables": {
        "color-brand-primary": "#0F766E",
        "color-brand-content": "#0B6A63",
        "color-brand-visited": "#0B6A63",
    },
    "dark_css_variables": {
        "color-brand-primary": "#2DD4BF",
        "color-brand-content": "#5EDCCB",
        "color-brand-visited": "#5EDCCB",
    },
}
pygments_style = "friendly"
pygments_dark_style = "monokai"

# The $ of a prompt is not part of the command.
copybutton_prompt_text = r"\$ |PS> "
copybutton_prompt_is_regexp = True

ogp_site_url = html_baseurl or "https://llm-sandbox.readthedocs.io/"
ogp_social_cards = {"enable": False}
linkcheck_ignore = [RAW + r"/install/.*"]
