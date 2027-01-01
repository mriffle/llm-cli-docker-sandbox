# Docker or Apptainer?

The sandbox needs a *container engine*: the program that keeps the agent apart
from the rest of your computer. It works with two of them.

```{figure-svg} choose-engine
If you can use Docker, use Docker. If you cannot, Apptainer may already be there.
```

## Side by side

| | Docker | Apptainer |
| --- | --- | --- |
| **Good for** | Laptops, workstations, your own server | Clusters and shared servers where Docker is not allowed |
| **Runs on** | Linux, macOS, Windows | Linux, and WSL2 on Windows |
| **Needs an administrator** | To install it, or to let you use it | No, where Apptainer is installed already |
| **The agents and the commands** | the same | the same |
| **Internet from a session** | everything | `https` only, through a proxy that the sandbox runs |
| **Where logins are kept** | in Docker's storage | in your home directory, readable by you alone |
| **The agent can use Docker** | [if you allow it](../tasks/containers.md) | no |

You can have both on one machine: install with `--runtime all`. Each keeps its own
logins and memory.

:::{admonition} On a server that you share with others
:class: important

With an ordinary Docker, everybody who may use Docker on the machine can also reach
what it stores, your agent's login included. If you do not trust the others with
that, use Apptainer. (Rootless Docker does not work here: the agent can read your project
there and not change it.)
:::

## Before you choose Apptainer on a cluster

- You need **Apptainer 1.2 or later**: `apptainer --version`. If it is a module, load
  it first: `module load apptainer`.
- The machine must reach the internet **directly**. One that gets out only through
  the site's own HTTP proxy will not work.
- Install **on the kind of machine you will run on**. The image is built there, in
  about a minute, and is not copied between machines.
- The installer checks that the machine can hold the sandbox, and says what is
  wrong if it cannot.

## You name the engine, always

No engine named means **Docker**. The sandbox never switches by itself, in either
direction: if Docker cannot be used it stops, and tells you when Apptainer is there.

So with Apptainer you say so twice: when you install, and when you start.

```{agent-tabs} bash
# install
curl -fsSL https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.sh | bash -s -- --runtime apptainer

# start
claude-sandbox --sandbox-runtime=apptainer
```

Or say it once for all, in your [shell's startup file](install.md), and leave the option off from then on:

```bash
export SANDBOX_RUNTIME=apptainer
```

:::{note}
Two options look alike and are different things:

- `--sandbox-runtime=apptainer` is what the *session itself* runs under.
- `--sandbox-apptainer` lets the *agent* run Apptainer containers inside its session,
  under either engine. See [](../tasks/containers.md).
:::

Next: [](install.md). For all that differs, see [](../reference/apptainer.md).
