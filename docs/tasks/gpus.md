# Use a GPU

**There is nothing to turn on.** If the computer has an NVIDIA GPU that the engine can
hand over, the agent has it. The launch says which:

```text
sandbox: GPU: NVIDIA GeForce RTX 4090 (--sandbox-no-gpu to leave it out)
```

## What your computer needs

| On | You need |
| --- | --- |
| Linux with Docker | the NVIDIA driver, and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html): after installing it, `sudo nvidia-ctk runtime configure --runtime=docker` and restart Docker |
| Linux with Apptainer | the NVIDIA driver |
| Windows, WSL2 or PowerShell | a current NVIDIA driver *in Windows*, and Docker Desktop on its WSL 2 backend. Install nothing inside WSL |
| macOS | not available: no CUDA |

## What the agent gets

The driver and `nvidia-smi`. PyTorch, JAX, TensorFlow and CuPy bring the rest of CUDA
with them, so `pip install` is enough. A project that compiles CUDA code itself needs
the CUDA toolkit, installed [into the project](tools.md).

It gets every GPU. To keep it to some, tell it in `CLAUDE.md` or `AGENTS.md` to set
`CUDA_VISIBLE_DEVICES`.

## With or without

| Option | What it does |
| --- | --- |
| `--sandbox-no-gpu`, or `SANDBOX_NO_GPU=1` | leave the GPU out |
| `--sandbox-gpu`, or `SANDBOX_GPU=1` | refuse to start without one. Also asks Docker when this computer shows no driver, for a Docker on another machine |

On a shared machine, remember that the agent can use GPU time and memory that others
are waiting for.

**No GPU where you expected one?** This says why:

```{agent-tabs} bash
claude-sandbox --sandbox-doctor
```
