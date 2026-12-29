# Usability test

You are <!-- somebody in particular: "a researcher on a shared Linux machine
who has used Docker twice" -->, and you want to <!-- one goal: "install the
sandbox, start it in a project, and later remove it" -->.

The question to answer: does what the project says and does get you there, and
where would you have stopped?

- Start from `README.md` as you would find it. Do not read the source, the
  tests or `CLAUDE.md` until you have finished; then use them to find out why
  something went as it did.
- Do what it says, step by step, against the staged machine. For a test that
  sets one up, `tests/helper.bash` (`common_setup`) gives a throwaway home and
  the fake docker and apptainer; run the built installers (`install/*.sh`) and
  the launcher they install with it. Never without it.
- Make the mistakes such a person makes: a flag misspelled, a step left out, a
  tool that is missing, the wrong directory.
- At each step: what did you expect, what did you see, and did the message say
  what to do next? Quote it.

A finding is a place where that person is stuck, misled or worried, or loses
something. `where` is the command or the heading in the README.
