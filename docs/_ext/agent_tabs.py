"""Commands for either agent, each whole, so that nobody has to edit one.

    ```{agent-tabs} bash
    claude-sandbox --sandbox-git --dangerously-skip-permissions
    ```

The commands are written once, for Claude Code. The reader gets two tabs, and
the one they choose stays chosen on every page. Where the two agents differ in
more than what is replaced below, write the two tabs out (see
get-started/first-session.md).
"""
from docutils import nodes
from docutils.parsers.rst import Directive
from docutils.statemachine import StringList

FOR_CODEX = [
    (" --dangerously-skip-permissions", ""),  # its autonomy is in its configuration
    ("claude-sandbox", "codex-sandbox"),
    ("install/claude.", "install/codex."),
    ("claude-install.sh", "codex-install.sh"),
]


class AgentTabs(Directive):
    optional_arguments = 1
    has_content = True

    def run(self):
        language = self.arguments[0] if self.arguments else "bash"
        claude = list(self.content)
        if not any("claude" in line for line in claude):
            raise self.error("there is no command for Claude Code in it")
        codex = []
        for line in claude:
            for old, new in FOR_CODEX:
                line = line.replace(old, new)
            codex.append(line)
        text = ["::::{tab-set}", ":sync-group: agent", ""]
        for label, key, lines in (("Claude Code", "claude", claude), ("Codex", "codex", codex)):
            text += [f":::{{tab-item}} {label}", f":sync: {key}", "", f"```{language}", *lines, "```", ":::", ""]
        text.append("::::")
        holder = nodes.Element()
        self.state.nested_parse(StringList(text, self.state.document.current_source), self.content_offset, holder)
        return holder.children


def setup(app):
    app.add_directive("agent-tabs", AgentTabs)
    return {"parallel_read_safe": True, "parallel_write_safe": True}
