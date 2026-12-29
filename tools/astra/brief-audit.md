# Audit of one part

Audit <!-- one part, by its files and functions -->.

The question to answer: <!-- one question, such as "can a session be given a
path of the host's that the launcher means to refuse?" -->

What it is meant to guarantee: <!-- where that is written: a section of the
README, of CLAUDE.md or of the plan -->

- Set down what has to hold for that guarantee to be true, and check each in
  the code: every path to it, both agents, both runtimes where both apply,
  and the PowerShell side where there is one.
- Look for what is assumed and not asked: a command that fails and is read as
  "fine", an answer that is empty, a link, a name with a space in it, another
  version of a tool.
- For each thing that has to hold, say which test would notice if it stopped.
