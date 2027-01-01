# Windows

The guide for Windows is now a page of the documentation:
**[Windows in depth](https://llm-sandbox.readthedocs.io/en/latest/reference/windows.html)**
([its source](docs/reference/windows.md)).

In short:

- **Route A, WSL2 (recommended).** Install WSL2 and Docker, and then use the Linux
  installers in the WSL2 terminal. This is also the way to use Apptainer on Windows.
- **Route B, PowerShell.** Needs Docker Desktop and PowerShell 7.3 or later.

```powershell
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/claude.ps1 | iex
irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.ps1  | iex
```
