# Code review of a change

Review the change `git diff BASE..HEAD`. <!-- or: `git show HEAD`, with --uncommitted -->

It says it does this: <!-- one or two sentences, as its author put it. A claim to check. -->

The question to answer: would you release it as it stands, and if not, what has
to be done first?

Look at these before anything else:

- What did the code do before that it no longer does? A check lost, weakened
  or skipped on one path; a message or an exit status that changed.
- Does anything that worked now fail? For a Docker user, compare with
  v1.8.1 and the list in `APPTAINER-PLAN.md` 5.10.
- Would the new tests fail if the code they are for were broken? Break it,
  one line at a time, and see.
- Do the documents say what the code does?

Read whole functions and who calls them, not the hunks alone. `install/` is
generated: read `src/` and `tests/`.
