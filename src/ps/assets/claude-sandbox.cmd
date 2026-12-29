@echo off
setlocal
set "NoDefaultCurrentDirectoryInExePath=1"
set "SANDBOX_PS1=%~dp0claude-sandbox.ps1"
where $PATH:pwsh >nul 2>nul
if errorlevel 1 goto nopwsh
rem Nothing above the exit line may change its length. Why is at the end.
rem The next line but one begins at a fixed byte of this file, for good.
rem ---------------
pwsh -NoProfile -ExecutionPolicy Bypass -File "%SANDBOX_PS1%" %*
exit /b %ERRORLEVEL%
:nopwsh
>&2 echo sandbox: claude-sandbox needs PowerShell 7.3 or later, and there is no pwsh on PATH.
>&2 echo sandbox:   Install it with:  winget install --id Microsoft.PowerShell --source winget
>&2 echo sandbox:   then run claude-sandbox again, in a new terminal.
exit /b 1

rem Shim so `claude-sandbox` works from cmd.exe and never trips execution policy.
rem Installed by the agent-sandbox installer (v@@VERSION@@).
rem
rem The exit line after the pwsh line begins at byte 392 of this file, and
rem has to in every release from now on. cmd.exe reads a batch file one
rem command at a time, by position, and opens the file again after each. An
rem upgrade replaces this file while a cmd.exe is still in the middle of it:
rem the one the upgrade was typed in, and any that has a session open. That
rem cmd.exe reads on in the new file from the position it had reached in
rem the old one. Every release up to v1.8.1 had reached byte 392, and this
rem one reaches the same byte when pwsh comes back, so what is there must
rem be the line that ends the run. Anything else there is run as a command
rem of its own, and the lines after it start the launcher a second time.
rem So: change nothing above that line without keeping its place, keep
rem what varies (the version) down here, and keep the pwsh line the last
rem thing before it.
rem
rem cmd.exe looks for a program in the current directory before PATH, and the
rem current directory is the project: a pwsh.bat left there would be run in
rem place of PowerShell. With NoDefaultCurrentDirectoryInExePath set it looks
rem on PATH alone, for `where` too, and $PATH: has `where` itself do the same.
rem
rem What was typed is on a line of its own, outside every pair of parentheses:
rem inside one, a closing parenthesis in an argument (--allowedTools Bash(git))
rem ends the block, and what comes after it is run as a command of its own.
