@echo off
rem Shim so `claude-sandbox` works from cmd.exe and never trips execution policy.
rem Installed by the agent-sandbox installer (v@@VERSION@@).
setlocal
rem cmd.exe looks for a program in the current directory before PATH, and the
rem current directory is the project: a pwsh.bat left there would be run in
rem place of PowerShell. With this set it looks on PATH alone, for `where` too,
rem and $PATH: has `where` itself do the same.
set "NoDefaultCurrentDirectoryInExePath=1"
set "SANDBOX_PS1=%~dp0claude-sandbox.ps1"
where $PATH:pwsh >nul 2>nul
if errorlevel 1 goto nopwsh
rem What was typed is on a line of its own, outside every pair of parentheses:
rem inside one, a closing parenthesis in an argument (--allowedTools Bash(git))
rem ended the block, and what came after it was run as a command of its own.
pwsh -NoProfile -ExecutionPolicy Bypass -File "%SANDBOX_PS1%" %*
exit /b %ERRORLEVEL%
:nopwsh
>&2 echo sandbox: claude-sandbox needs PowerShell 7.3 or later, and there is no pwsh on PATH.
>&2 echo sandbox:   Install it with:  winget install --id Microsoft.PowerShell --source winget
>&2 echo sandbox:   then run claude-sandbox again, in a new terminal.
exit /b 1
