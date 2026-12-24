@echo off
rem Shim so `codex-sandbox` works from cmd.exe and never trips execution policy.
rem Installed by the agent-sandbox installer (v@@VERSION@@).
setlocal
set "SANDBOX_PS1=%~dp0codex-sandbox.ps1"
where pwsh >nul 2>nul
if %ERRORLEVEL%==0 (
  pwsh -NoProfile -ExecutionPolicy Bypass -File "%SANDBOX_PS1%" %*
) else (
  >&2 echo sandbox: codex-sandbox needs PowerShell 7.3 or later, and there is no pwsh on PATH.
  >&2 echo sandbox:   Install it with:  winget install --id Microsoft.PowerShell --source winget
  >&2 echo sandbox:   then run codex-sandbox again, in a new terminal.
  exit /b 1
)
exit /b %ERRORLEVEL%
