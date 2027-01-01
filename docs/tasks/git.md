# Use Git and GitHub

The agent can **commit** from the start. To **push**, or to open a pull request, add
`--sandbox-git`.

```{figure-svg} git-credential
Your name and email always go in. A token goes in only when you ask, for that one session.
```

```{agent-tabs} bash
claude-sandbox --sandbox-git --dangerously-skip-permissions
```

Your computer looks the token up, where it already keeps it: `$GH_TOKEN`, then
`gh auth token`, then your git credential helper. If `git push` works for you over
https, there is usually nothing to set up.

With a github.com token, the GitHub command line **`gh` is logged in as well**, so the
agent can open pull requests, read issues and fetch CI logs. You do not need `gh` on
your own computer.

:::{admonition} A token is a real key
:class: warning

The agent can do whatever the token allows, merging a pull request included. Use a
[fine-grained token](https://github.com/settings/personal-access-tokens) for just the
repositories it works on, and leave `--sandbox-git` off when it has no reason to push.
Other tools read `GH_TOKEN` too: a release script in the project that publishes when
it finds one will find one.
:::

## Good to know

- **Use https remotes.** Your SSH keys are not in the sandbox, so `git@github.com:…`
  cannot push. Change a repository over with
  `git remote set-url origin https://github.com/you/repo.git`.
- **Only the host your project comes from** gets the token: the one in
  `git remote -v`. After an earlier session has worked in a project, have a look at it
  before you use the option.
- **A folder of repositories works too.** Start above several clones, and there is a
  credential for the host of each.
- **To pass nothing at all**, not even your name, set `SANDBOX_NO_GIT=1`.

To see what would be passed, without starting a session (it never shows the token):

```{agent-tabs} bash
claude-sandbox --sandbox-git --sandbox-doctor
```

Two accounts on one host, GitHub Enterprise, or a token that was not found? See
[](../reference/git.md).
