# Run containers inside a session

Some projects need containers: tests that start a database, a build that makes an
image, a pipeline that runs in them. There are two ways to let the agent do that, and
they differ in one thing that matters.

```{figure-svg} containers
Docker containers start beside the sandbox, on your computer. Apptainer containers start inside it.
```

| | `--sandbox-docker` | `--sandbox-apptainer` |
| --- | --- | --- |
| The agent can use | Docker, `buildx` and `compose` | Apptainer |
| Does the sandbox still protect you? | **No, not in that session** | Yes |
| To set up | nothing | once: add Apptainer to the image |
| Works with the engine | Docker | Docker or Apptainer |

## Docker

```{agent-tabs} bash
claude-sandbox --sandbox-docker --dangerously-skip-permissions
```

:::{admonition} This opens the sandbox
:class: danger

Whoever can use Docker can start a container that reads and changes any file on the
computer. You could do that already; now the agent can. Use it only for projects that
need it. The launcher warns you every time.
[Rootless Docker](https://docs.docker.com/engine/security/rootless/) limits the damage
to your own account.
:::

- **Mount only what is in the project.** `docker run -v "$PWD:/app"` works. A path that
  exists only in the session, such as its `/tmp`, turns up as an *empty directory*.
- **Containers stay when the session ends.** Ask for `--rm` in your `CLAUDE.md` or
  `AGENTS.md`, and look at `docker ps -a` now and then.
- It needs a Docker on this machine (not `tcp://` or `ssh://`), and does not work in
  native Windows PowerShell. Use WSL2 there.

## Apptainer

**Once**, put Apptainer into the image. It adds about 200 MB, and later upgrades
remember it.

```{agent-tabs} bash
claude-sandbox --sandbox-upgrade --with-apptainer
```

(In Windows PowerShell, [options are spelled differently](../reference/windows.md#options-for-the-installer).)

Then start with:

```{agent-tabs} bash
claude-sandbox --sandbox-apptainer --dangerously-skip-permissions
```

The agent can now `apptainer pull`, `run`, `exec` and `build`.

- **To keep downloaded images** between sessions, have the agent set
  `APPTAINER_CACHEDIR` to a directory in the project.
- **If `apptainer build` complains about `fakeroot`**, add
  `--ignore-fakeroot-command`. Alpine images need it, and every build does when the
  sandbox itself runs under Apptainer.
- It has been tried on Linux and WSL2, and not on macOS or native Windows.

### Ubuntu 23.10 and later, with Docker: one step more

Ubuntu stops containers from doing what Apptainer needs, until an administrator allows
it. If that is your computer, the launch stops and prints these commands. Run them once:

```bash
sudo tee /etc/apparmor.d/sandbox-userns >/dev/null <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile sandbox-userns flags=(unconfined) {
  userns,
}
EOF
sudo apparmor_parser -r /etc/apparmor.d/sandbox-userns
```

This covers every user and both agents, and survives a restart. If your administrator
has loaded such a profile under another name, set `SANDBOX_APPARMOR_PROFILE` to it.

What the option opens is in [](../understand/security.md#what-sandbox-apptainer-opens).

:::{note}
This is not the same as running the sandbox itself *under* Apptainer. That is
`--sandbox-runtime=apptainer`: see [](../get-started/engines.md).
:::
