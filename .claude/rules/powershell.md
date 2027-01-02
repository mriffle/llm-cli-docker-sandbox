---
paths:
  - "src/ps/**"
  - "tests/integration/powershell.bats"
  - "tests/windows/**"
  - "tests/unit/shim.bats"
  - "tests/fixtures/v1.8.1/*.ps1"
---

# PowerShell, cmd.exe and Windows

Write for PowerShell 7.3 and later; anything older is refused
(`Assert-PowerShell`, and the `.cmd` shim where there is no `pwsh`). One
exception: the whole text of an installer and of a launcher must still *parse*
under Windows PowerShell 5.1, because that is how the refusal gets said. So no
`? :`, `??` or `&&`, and nothing runs before `Assert-PowerShell`: above its last
line a launcher only defines things. (`powershell -File` on a saved installer
is not covered: no byte order mark, so 5.1 gives parse errors. `irm ... | iex` is
what is documented.) `SANDBOX_FAKE_PSVERSION` and `SANDBOX_FAKE_PWSH` stage the
refusal on Linux; the first can only make a PowerShell *older*, because a test
seam must never be a way past a refusal.

The bash twin of each function is in `written-twice.md`: a fix to one is a fix to
both. What only real Windows shows is in `tests/windows/launcher.ps1`, run by CI's
`windows-smoke`. When something passes here and fails on a runner, compare the
versions of the tools first, then the bytes of the checkout.

## Passing arguments to a program

- **PowerShell before 7.3 does not pass a quote inside an argument.** The quote
  ends it, and git's `user.name`, which a session can write, became
  `--privileged` and `-v C:\Users:/host`. No script can fix that, so those
  versions are refused. A session can still ask for the old way
  (`$PSNativeCommandArgumentPassing`) or make errors of non-zero exits
  (`$PSNativeCommandUseErrorActionPreference`): both entry functions set the two
  for themselves. A batch file cannot show this in a test; the stand-in on
  Windows is a compiled program.
- **A batch file is not a program, and 7.3 does not make one safe.** cmd.exe
  reads `&`, `|` and quotes by rules of its own first. A `docker`, `git` or `gh`
  that resolves to a `.cmd` or `.bat` is refused (`Assert-Programs`).
- **PowerShell reads a program's output in the console's encoding, and git
  writes UTF-8.** `Invoke-Git` sets the console to UTF-8 for the call and puts
  it back.
- **In pwsh, `"$_"` of a native stderr line is not its text.** An empty one comes
  through `2>&1` as `System.Management.Automation.RemoteException`. Use
  `$_.Exception.Message`.
- **PowerShell gives `$null` to a .NET string as an empty one, and what an
  empty environment variable is changed in 7.5.** Up to .NET 8 setting `""`
  removed the variable; from .NET 9 it is there and empty, and git stops at an
  empty `GIT_DIR`. Remove one with `Set-ProcessVariable NAME $null`.

## Words the user typed

- **`pwsh -File script.ps1` reads the script's arguments as parameters,
  and splits a word that begins with a dash at its colon**
  (`--sandbox-ro=C:\data` becomes two). No switch turns it off. A launcher that
  is the file the process was started for takes its words from the process's
  argument list (`Get-TypedWords`).
- **In PowerShell, writing out the items of a list unrolls an item that is
  itself a list.** Typed in a window, `Read,Write` is one word holding two. Use
  `, $w`.
- **A window hands `-Name:Value` to a script without parameters as two
  words**, `-Name:` and `Value`. `Invoke-Upgrade` reads both forms.
- **An array splatted at a script block is positional.** `& $block @words` gave
  `-Check` to the first parameter that takes a value. `Invoke-Upgrade` sorts the
  words into a hashtable first.
- **`return ,$list` and `@(...)` do not go together.** `@()` then holds the list as
  one object, and two profile volumes were one name. Write the items out and let
  the caller collect them.
- **The first upgrade to a release is made by the old launcher and the new
  installer.** Launchers up to v1.8.1 hand `-Force` over by position, as
  `-Prefix`; the installer refuses a directory that is one of its own options
  (`Assert-DirGiven`). When a fix is in the thing an upgrade replaces, ask what
  the one not yet replaced will do to the new half.

## The window the script runs in

- **`exit` in a script piped into `iex` closes the window it was typed in**, and
  the message with it. `Stop-Installer` exits everywhere but in a window, where
  it sets `$LASTEXITCODE` and throws. "Is this a window?" means: is no script file
  running anywhere above (`Get-PSCallStack`), and has the process a keyboard and
  nothing to run. Asking whether it was started with `-File` or `-Command` is the
  wrong question: a script that runs `iex` then went on after a refusal. No bare
  `exit` in `src/ps/lib.ps1` or the two installers, and `$ErrorActionPreference`
  is set inside `Invoke-Installer`, or it is the window's from then on.
- **A `.ps1` typed in a window runs in that window's process.** A git credential
  put in the environment stays there: `Clear-GitSecrets`, in a `finally`, takes
  it out and restores what was there.
- **No function may have a name that the script's last line begins with.** Cut
  three bytes short, `Invoke-Installer` was `Invoke-Install`, which installed
  without the version check. Every cut of the last line is tested.
- **Windows PowerShell 5.1 reads a script without a byte order mark in the
  machine's old code page**, where the last byte of a dash is a closing quote.
  `Get-LauncherText` puts the mark in the installed launcher.

## Paths and names

- **`(Get-Location).Path` is PowerShell's name for a directory, not the file
  system's.** On a network share or a made drive docker cannot use it.
  `ProviderPath` is the path.
- **On Windows a link is not always a link to .NET.** `ln -s` in a Linux container
  on a Windows drive makes WSL's own kind (tag `0xA000001D`), which has no
  `LinkTarget`, and which docker's Linux side follows. Windows cannot read where
  it leads, so it is refused. It is told from a cloud folder's placeholders,
  which must go on working, by the name-surrogate bit (`Test-DeadLink`).
- **A Windows account name is not a docker name.** `Get-ImageUser` and
  `Get-VolumeUser` change only a name docker refuses, judged on the *whole* image
  name: every name that worked must keep its volumes, which hold the logins.
- **CI's Windows runner checks the repository out with Windows line
  endings, and nothing else does.** `Get-AssetSha` hashes what will be written,
  not the text as it stands in the script.

## The `.cmd` shim

- **cmd.exe reads a batch file by position, and opens it again after every
  command.** An upgrade replaces the shim while a cmd.exe is in the middle of
  the old one, which reads on in the new file at the same byte: a `-p` job ran
  twice. So `exit /b %ERRORLEVEL%` begins at byte 392 (Codex: 390), the `pwsh` line
  is directly before it, and **nothing above that line may change its length, in
  any release**. What varies, the version, is below the last `exit`.
  `tests/unit/shim.bats` holds the byte. In such a test count what ran, not the
  exit code: a batch file started without `call` never comes back.
- **cmd.exe looks in the current directory before `PATH`, and the current
  directory is the project**, where a session can leave a `pwsh.bat`. The shim
  sets `NoDefaultCurrentDirectoryInExePath` and asks `where $PATH:pwsh`. A
  planted `claude-sandbox.bat` cannot be helped; `docs/reference/windows.md` says so.
- **In a batch file, a `)` in `%*` ends the parenthesised block it is in**
  (`Bash(git:*)`). `pwsh` is on a line of its own, reached by labels and `goto`.
