# Git in depth

[](../tasks/git.md) is enough for most people. This page is for two accounts on one host,
several repositories, GitHub Enterprise, and for when a token was not found.

## Where the token comes from

With `--sandbox-git`, your computer looks in this order and takes the first it finds:

1. `$GH_TOKEN` or `$GITHUB_TOKEN` in your shell, for github.com;
2. `gh auth token`, if you have `gh` and it is logged in to that host;
3. your git credential helper: macOS Keychain, Windows Credential Manager, libsecret,
   Git Credential Manager, or a plain file.

This says what it found, and never shows it:

```{agent-tabs} bash
claude-sandbox --sandbox-git --sandbox-doctor
```

**Only https.** An `ssh://` or `git@host:path` remote uses a key, and there is none to
pass on. The launcher says so. (An `http://` remote is read for its host; the token is
still offered over https alone.)

## Two accounts on one host

Name the account in the remote's address, or in git's configuration, as you would for git
itself:

```bash
git remote set-url origin https://work@github.com/org/repo.git
# or
git config credential.https://github.com.username work
```

With neither, a helper that has two accounts answers with the first. A token in
`$GH_TOKEN` or from `gh` is used before either is looked at, whichever account it is.

## A folder of repositories

Started in a directory that holds several clones and has no `origin` of its own,
`--sandbox-git` looks at the clones directly in it and passes one credential for each
host:

```text
$ cd ~/work            # ~/work/api, ~/work/web, ~/work/infra are clones
$ claude-sandbox --sandbox-git --dangerously-skip-permissions
sandbox: --sandbox-git: forwarding a credential for github.com, the remote of a repository below this directory
```

Each host gets its own token and is never offered another's. A host for which nothing is
found is named and skipped. An account that a single clone names is not used here; one in
your own git configuration is. In a repository with an `origin`, only that one counts.

## GitHub Enterprise

The agent can push, and `gh` is not logged in. In a session started in *one* clone from
that host, `gh` can use the token the session has:

```bash
GH_HOST=github.example.com GH_ENTERPRISE_TOKEN="$SANDBOX_GIT_TOKEN" gh pr list
```

On a `*.ghe.com` host the second variable is `GH_TOKEN`.

:::{warning}
Do not copy that into a session started above several repositories. There
`SANDBOX_GIT_TOKEN` belongs to the first host the launcher named, `SANDBOX_GIT_TOKEN_2` to
the second, and the wrong one would hand your github.com token to another server.
:::

## When nothing is forwarded

| What you see | Why, and what to do |
| --- | --- |
| no credential stored for the host | `git push` would ask you as well. Log in with `gh auth login`, or push once by hand |
| a helper in the repository was passed over | Only *your* helpers are asked. Set it with `git config --global` |
| other settings were passed over (`credential.namespace`, …) | The same: put them in your global configuration |
| git 2.31 or later is needed | An older git cannot say which settings are yours. Where the project's are not the same as those outside it, nothing is passed |
| the repository has no helper | It says `helper =` with nothing after it, which means "none here" |

Your helpers are asked from outside the project. One that decides by the directory it is
run in answers as it would there.

## Your name and email

They are read where you start, so a repository's own `user.email` is respected. They are
passed in the environment, and nothing is written to your `.git/config`. Without them the
agent could not commit, or would make a name up.

`SANDBOX_NO_GIT=1` passes no name and no token, `--sandbox-git` or not.
