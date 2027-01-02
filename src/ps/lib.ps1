# ---------------------------------------------------------------------------
# lib.ps1 — shared helpers for the native-Windows sandbox installers.
#
# Mirrors src/lib/common.sh. Differences that matter on this route: Docker
# Desktop papers over Linux file ownership for Windows bind mounts, so no
# UID/GID build args; and WSL2 is a hard prerequisite because it is the
# engine Docker Desktop runs Linux containers on.
#
# Test seams: SANDBOX_FAKE_HOME, SANDBOX_FAKE_PLATFORM, SANDBOX_FAKE_USER,
# SANDBOX_FAKE_PSVERSION, SANDBOX_FAKE_PWSH, SANDBOX_FAKE_UPSTREAM,
# SANDBOX_FAKE_USERPATH_FILE.
# ---------------------------------------------------------------------------

$script:ExitMissingDocker = 10
$script:ExitDockerUnreachable = 11
$script:ExitNoWsl = 12
$script:ExitUnsupported = 78

# ---- output ---------------------------------------------------------------

function Say  { param([string]$Text = '') if (-not $script:Quiet) { [Console]::Error.WriteLine($Text) } }
function Step { param([string]$Text) if (-not $script:Quiet) { [Console]::Error.WriteLine("==> $Text") } }
function Ok   { param([string]$Text) if (-not $script:Quiet) { [Console]::Error.WriteLine("  $Text") } }
function Info { param([string]$Text) if (-not $script:Quiet) { [Console]::Error.WriteLine("  $Text") } }
function Warn { param([string]$Text) [Console]::Error.WriteLine("warning: $Text") }
function Oops { param([string]$Text) [Console]::Error.WriteLine("error: $Text") }

# Numbered remediation list; an empty string emits a separator.
function Remedy {
    param([string[]]$Steps)
    Say ''
    [Console]::Error.WriteLine('How to fix:')
    $n = 0
    foreach ($s in $Steps) {
        if ([string]::IsNullOrEmpty($s)) { [Console]::Error.WriteLine('') }
        else { $n++; [Console]::Error.WriteLine(("  {0}. {1}" -f $n, $s)) }
    }
    Say ''
}

function Fail { param([string]$Text, [int]$Code = 1) Oops $Text; Stop-Installer $Code }

# ---- how the installer ends -----------------------------------------------
# The installer ends with `exit`, and whoever started it reads the code: a
# script that runs it, `pwsh -File`, `pwsh -Command`, a pwsh that is fed its
# commands. The one exception is a window somebody is typing in, where
# `irm ... | iex` runs the installer in the window itself: `exit` would close
# it and take the message with it. There the installer stops where it is, with
# the code in $LASTEXITCODE: Stop-Installer throws, and Invoke-Installer, which
# every installer ends in, catches it.

$script:Stopped = $false

# True when `exit` would close a window that goes on being used. Not when a
# script file is running anywhere above this, the installer's own included:
# there `exit` ends that script, as its author expects. Otherwise it is a
# window when the process was told to stay (-NoExit), or was started with
# nothing to run and reads what it runs from a keyboard. PowerShell takes any
# unambiguous beginning of an option's name.
function Test-ExitClosesWindow {
    if (@(Get-PSCallStack | Where-Object { $_.ScriptName }).Count -gt 0) { return $false }
    if ($Host.Name -ne 'ConsoleHost') { return $true }
    foreach ($a in @([Environment]::GetCommandLineArgs() | Select-Object -Skip 1)) {
        if ($a -notmatch '^(?:--?|/)(\w+)') { continue }
        $k = $Matches[1].ToLowerInvariant()
        if ($k.Length -ge 3 -and 'noexit'.StartsWith($k)) { return $true }
        if ($k -eq 'ec' -or $k -eq 'cwa') { return $false }
        foreach ($name in @('command', 'file', 'encodedcommand', 'commandwithargs')) {
            if ($name.StartsWith($k)) { return $false }
        }
    }
    return (-not [Console]::IsInputRedirected)
}

function Stop-Installer {
    param([int]$Code = 0)
    if (-not (Test-ExitClosesWindow)) { exit $Code }
    $global:LASTEXITCODE = $Code
    $script:Stopped = $true
    throw 'the installer has stopped'
}

# The window this runs in may have either of the last two set otherwise. The
# first decides whether a quote inside an argument reaches docker as part of
# it; the second would make an error of a docker that answers "no such image".
# All three are this function's alone, and reach everything it calls: piped
# into iex, a setting made outside a function would be the window's from then
# on.
function Invoke-Installer {
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandArgumentPassing = 'Standard'
    $PSNativeCommandUseErrorActionPreference = $false
    try { Assert-PowerShell; Invoke-Main } catch { if (-not $script:Stopped) { throw } }
}

# @include ps/shared.ps1

# ---- the PowerShell this needs ----------------------------------------------
# Which one, and why, is with $script:MinPowerShell above. Windows PowerShell
# 5.1, which every Windows has, is older, so all of this file has to stay
# something 5.1 can read: it is how the refusal gets said.

# Said through the host, which shows it in every kind of window; the console's
# own stream, which the rest of this file writes to, is not shown by all.
function Assert-PowerShell {
    $have = Get-PowerShellVersion
    if ((Compare-SandboxVersion $have $script:MinPowerShell) -ge 0) { return }
    $name = if ((Compare-SandboxVersion $have '6') -lt 0) { "Windows PowerShell $have" } else { "PowerShell $have" }
    $other = Get-PwshVersion
    $lines = @(
        "error: This installer needs PowerShell $script:MinPowerShell or later, and this is $name.",
        '       Older ones do not pass arguments to docker safely.',
        '',
        'How to fix:')
    if ($other -and (Compare-SandboxVersion $other $script:MinPowerShell) -ge 0) {
        $lines += @(
            "  1. PowerShell $other is installed on this machine. Start it:  pwsh",
            '  2. Run the install command again there')
    } else {
        $lines += @(
            '  1. Install a current PowerShell:',
            '       winget install --id Microsoft.PowerShell --source winget',
            '  2. Open it: "PowerShell 7" in the Start menu, or  pwsh  in a new terminal',
            '  3. Run the install command again there')
    }
    $lines += @('', 'Nothing was installed.')
    foreach ($line in $lines) { $Host.UI.WriteErrorLine($line) }
    Stop-Installer $script:ExitUnsupported
}

function Test-HaveCommand { param([string]$Name) [bool](Get-Command $Name -ErrorAction SilentlyContinue) }

# ---- identity and paths ---------------------------------------------------

function Get-SandboxHome {
    if ($env:SANDBOX_FAKE_HOME) { return $env:SANDBOX_FAKE_HOME }
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return $HOME
}

# The account's name, and the forms of it that docker takes (Get-SandboxUser,
# Get-VolumeUser, Get-ImageUser), are among the shared rules above.

function Get-StateDir {
    if ($env:SANDBOX_STATE_DIR) { return $env:SANDBOX_STATE_DIR }
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA 'agent-sandbox') }
    return (Join-Path (Get-SandboxHome) '.agent-sandbox')
}

function Get-ManifestPath { Join-Path (Get-StateDir) "$script:Agent.manifest" }

# ---- hashing and atomic writes -------------------------------------------

function Get-StringSha256 {
    param([string]$Text)
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))
    return [Convert]::ToHexString($hash).ToLowerInvariant()
}

# The hash an embedded asset will have once written. Write-AtomicText writes
# every line ending as a line feed and appends exactly one newline, so the
# raw string would never match the file; and the installer read from a file
# that has Windows line endings (a clone made with core.autocrlf) carries
# them into its embedded text, where -Check then called everything out of
# date and every run rewrote what was current.
function Get-AssetSha { param([string]$Content) Get-StringSha256 (($Content -replace "`r`n", "`n") + "`n") }

function Get-FileSha {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 'missing' }
    (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLower()
}

# The launcher as it is written: with a byte order mark, the one file here that
# has one. The launcher refuses a PowerShell older than it needs, and has to be
# read correctly to say so. Windows PowerShell 5.1, which is what a window is
# unless pwsh was asked for, takes a script without a mark to be in the
# machine's old code page: there the last byte of a dash is a closing quote,
# and the launcher does not parse. A character of the text, so that its hash is
# of what is written.
function Get-LauncherText { return ([string][char]0xFEFF + $AssetLauncher) }

# LF endings and no BOM: these files are read by Linux containers.
function Write-AtomicText {
    param([string]$Path, [string]$Content)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $tmp = "$Path.tmp$([System.IO.Path]::GetRandomFileName())"
    $text = ($Content -replace "`r`n", "`n") + "`n"
    [System.IO.File]::WriteAllBytes($tmp, [System.Text.UTF8Encoding]::new($false).GetBytes($text))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Backup-File {
    param([string]$Path)
    $bak = "$Path.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item -LiteralPath $Path -Destination $bak -Force
    return $bak
}

# ---- platform preflight ---------------------------------------------------

function Test-IsWindows {
    if ($env:SANDBOX_FAKE_PLATFORM) { return $env:SANDBOX_FAKE_PLATFORM -eq 'windows' }
    return $IsWindows
}

function Assert-Windows {
    if (Test-IsWindows) { return }
    Oops "This installer is for native Windows."
    Remedy @(
        "On Linux, macOS or inside WSL, use the shell installer instead:",
        "   curl -fsSL $script:RawBase/install/$script:Agent.sh | bash"
    )
    Stop-Installer $script:ExitUnsupported
}

# Docker Desktop runs Linux containers on WSL2, so a missing or v1-only WSL
# is worth naming precisely rather than letting `docker build` fail obscurely.
function Assert-Wsl2 {
    if (-not (Test-HaveCommand 'wsl.exe')) {
        Oops "WSL2 is not installed, and Docker Desktop needs it to run Linux containers."
        Remedy @(
            "Open PowerShell as Administrator and run:  wsl --install",
            "Reboot when prompted, then finish the Ubuntu first-run setup",
            "Re-run this installer in a normal (non-admin) PowerShell"
        )
        Stop-Installer $script:ExitNoWsl
    }

    $listing = (& wsl.exe -l -v 2>&1 | Out-String) -replace "`0", ''
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($listing)) {
        Warn "could not query WSL distributions; continuing"
        return
    }
    # A distro line ends in its version column. Any '2' means we are fine.
    $versions = [regex]::Matches($listing, '(?m)\s(\d)\s*$') | ForEach-Object { $_.Groups[1].Value }
    if ($versions.Count -gt 0 -and ($versions -notcontains '2')) {
        Oops "WSL is installed, but every distribution is still on WSL1."
        Remedy @(
            "List your distributions:  wsl -l -v",
            "Upgrade one:  wsl --set-version <distro> 2",
            "Make it the default for new installs:  wsl --set-default-version 2",
            "Re-run this installer"
        )
        Stop-Installer $script:ExitNoWsl
    }
}

# docker, git and gh must be programs (Get-BatchFile, among the shared rules,
# says why). The launcher refuses a batch file, so an install beside one would
# not start: said here, before anything is written.
function Assert-Programs {
    foreach ($name in @('docker', 'git', 'gh')) {
        $file = Get-BatchFile $name
        if (-not $file) { continue }
        Oops "$name on this machine is a batch file ($file), and the sandbox does not run one."
        Say ''
        Say 'cmd.exe runs a batch file, and takes its arguments apart in ways PowerShell cannot'
        Say 'guard against: a value read from a project could become a command on this machine.'
        Remedy @(
            "Put the program itself ($name.exe) ahead of the batch file on your PATH",
            "Check with:  (Get-Command $name).Source",
            "Re-run this installer"
        )
        Say 'Nothing was installed.'
        Stop-Installer $script:ExitUnsupported
    }
}

function Assert-Docker {
    if (-not (Test-HaveCommand 'docker')) {
        Oops "Docker Desktop is not installed (no ``docker`` on PATH)."
        Remedy @(
            "Install it:  winget install -e --id Docker.DockerDesktop",
            "   (or download from https://www.docker.com/products/docker-desktop/)",
            "Note: Docker Desktop requires a paid subscription for larger",
            "   organisations (250+ employees or `$10M+ revenue) — check yours.",
            "Launch Docker Desktop once and let it finish starting",
            "In Settings -> General, keep 'Use the WSL 2 based engine' enabled",
            "Re-run this installer"
        )
        Stop-Installer $script:ExitMissingDocker
    }

    $info = (& docker info 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        Oops "Docker is installed but not responding."
        Say ''
        Say ($info.Trim() -split "`n" | Select-Object -Last 5 | Out-String).Trim()
        Remedy @(
            "Start Docker Desktop and wait for the whale icon to stop animating",
            "Verify with:  docker info",
            "Re-run this installer"
        )
        Stop-Installer $script:ExitDockerUnreachable
    }

    $osType = (& docker info -f '{{.OSType}}' 2>&1 | Out-String).Trim()
    if ($osType -and $osType -ne 'linux') {
        Oops "Docker is in Windows-container mode; these images are Linux images."
        Remedy @(
            "Right-click the Docker Desktop tray icon",
            "Choose 'Switch to Linux containers...'",
            "Re-run this installer"
        )
        Stop-Installer $script:ExitDockerUnreachable
    }
}

# ---- docker helpers -------------------------------------------------------

function Test-DockerImage { param([string]$Image) & docker image inspect $Image 2>&1 | Out-Null; return $LASTEXITCODE -eq 0 }
function Test-DockerVolume { param([string]$Volume) & docker volume inspect $Volume 2>&1 | Out-Null; return $LASTEXITCODE -eq 0 }

function Get-ImageLabel {
    param([string]$Image, [string]$Label)
    $v = (& docker image inspect -f "{{index .Config.Labels `"$Label`"}}" $Image 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return '' }
    return $v
}

# The login profiles the launcher's --sandbox-profile has created for this
# user and agent, as volume names. The launcher names them
# <agent>-profile-<name>-<user>, and a profile name is lowercase letters,
# digits and _ only. A name with a dash in it is another user's volume (for
# bob, claude-profile-a-work-bob is profile "a" of the user work-bob), and is
# left alone. One name at a time, for the caller to collect.
function Get-ProfileVolumes {
    $out = (& docker volume ls -q 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { return }
    Select-ProfileVolumes ($out -split "`n")
}

# The same, out of a list of names.
function Select-ProfileVolumes {
    param([string[]]$Names)
    $prefix = "$script:Agent-profile-"
    $suffix = "-$(Get-VolumeUser)"
    foreach ($v in $Names) {
        $v = "$v".Trim()
        if ($v.Length -le ($prefix.Length + $suffix.Length)) { continue }
        if (-not $v.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        if (-not $v.EndsWith($suffix, [StringComparison]::Ordinal)) { continue }
        $name = $v.Substring($prefix.Length, $v.Length - $prefix.Length - $suffix.Length)
        if (Test-ProfileName $name) { $v }
    }
}

function New-DockerVolume {
    param([string]$Volume)
    if (Test-DockerVolume $Volume) { return }
    & docker volume create $Volume | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "could not create docker volume: $Volume" }
    Ok "created volume $Volume"
}

# The image's agent user, asked of the image rather than assumed. Windows
# builds do not pass UID args, so this is whatever the Dockerfile defaulted to.
function Get-ImageAgentUid {
    param([string]$Image)
    $uid = (& docker run --rm --entrypoint id $Image -u 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $uid -notmatch '^\d+$') { return '1001' }
    return $uid
}

# ---- manifest -------------------------------------------------------------

function Read-Manifest {
    $path = Get-ManifestPath
    $map = @{}
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $map }
    foreach ($line in Get-Content -LiteralPath $path) {
        $i = $line.IndexOf('=')
        if ($i -gt 0) { $map[$line.Substring(0, $i)] = $line.Substring($i + 1) }
    }
    return $map
}

function Get-ManifestValue {
    param([string]$Key, [string]$Default = '')
    $m = Read-Manifest
    if ($m.ContainsKey($Key)) { return $m[$Key] }
    return $Default
}

function Test-Installed { Test-Path -LiteralPath (Get-ManifestPath) -PathType Leaf }

# Where the launcher, or the Dockerfile, goes: where the option says, else
# where the last install put it, else the usual place. An upgrade is the
# install command with no options, from the README or from --sandbox-upgrade,
# and has to land where the install did: written elsewhere, the new launcher
# is not the one PATH finds first, and -Uninstall removes neither.
#
# One that is given is made whole against the directory it was typed in.
# Recorded as typed, `-Prefix bin` would mean another directory to every
# later run that is started somewhere else.
#
# One that is remembered is used only while it is still there. Every manifest
# has both lines, a default install's too, as whole paths, and an account
# that is renamed or a profile that moves leaves them naming nothing. The
# usual place is used then, as v1.8.1 used it, and said. (For -Check and
# -Uninstall too, which look where an install would go.)
$script:UnknownDirs = @()
function Get-InstallDir {
    param([string]$Given, [string]$Key, [string]$Default)
    if ($Given) {
        $option = '-SrcDir'
        if ($Key -eq 'bin_dir') { $option = '-Prefix' }
        Assert-DirGiven $option $Given
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Given)
    }
    $recorded = Get-ManifestValue $Key ''
    if (-not $recorded) { return $Default }
    # Only a whole path. Up to v1.8.1 -Prefix and -SrcDir were recorded as
    # they were typed: a relative one is whatever has that name under the
    # directory this run is started in, a project's own src\Dockerfile.
    if (-not [System.IO.Path]::IsPathFullyQualified($recorded)) {
        Warn "the last install recorded $recorded, a relative name, which names no place from here: $Default is used. What is in the old place is left there."
        # -Uninstall removes nothing from the usual place for it: that install
        # put nothing there, so what is there is somebody's own.
        $script:UnknownDirs += $Key
        return $Default
    }
    if (Test-Path -LiteralPath $recorded -PathType Container) {
        # And only one that can still be written: a profile that was copied
        # to a new place, with the old one left readable for a while.
        if ($recorded -eq $Default -or (Test-DirWritable $recorded)) { return $recorded }
        Warn "the last install went to $recorded, which cannot be written to now: $Default is used"
        return $Default
    }
    if ($recorded -ne $Default) {
        Warn "the last install went to $recorded, which is no longer there: $Default is used"
    }
    return $Default
}

# The installer's own options. A directory that is given as one of them is
# no directory.
$script:OptionNames = @('Check', 'Force', 'Uninstall', 'Purge', 'Yes', 'NoBuild', 'WithApptainer', 'WithoutApptainer',
    'NoPathEdit', 'PrintPath', 'Quiet', 'Version', 'Help', 'Prefix', 'SrcDir', 'Runtime')

# Refuse -Prefix or -SrcDir with an option for its value: `-Force`, any
# beginning of an option's name, or a word with two dashes.
#
# Every launcher up to v1.8.1 handed what followed --sandbox-upgrade to the
# installer by position, and the first position is -Prefix. So the upgrade
# to this release, typed as `claude-sandbox --sandbox-upgrade -Force` in a
# project, would put the launcher into a directory called -Force there, add
# that to PATH and remember it, while the name typed went on running the
# old one. A launcher in a project is a file a session can write.
function Assert-DirGiven {
    param([string]$Option, [string]$Value)
    $isOption = $Value.StartsWith('--')
    if (-not $isOption -and $Value -match '^-([A-Za-z]+)$') {
        $word = $Matches[1]
        $isOption = (@($script:OptionNames | Where-Object { $_ -like "$word*" }).Count -gt 0)
    }
    if (-not $isOption) { return }
    Oops "$Option was given `"$Value`", which is an option and no directory."
    Say ''
    Say 'A launcher older than v1.9.0 hands what follows --sandbox-upgrade to the installer'
    Say 'by position, and the first word arrives as the directory to install into.'
    Say 'Nothing was installed. Upgrade with nothing after it, or run the installer'
    Say 'itself with the options you want:'
    Say "  $script:LauncherName --sandbox-upgrade"
    Say "  & ([scriptblock]::Create((irm $script:RawBase/install/$script:Agent.ps1))) $Value"
    Stop-Installer 64
}

# Whether a file can be made in a directory, asked by making one: on Windows
# nothing else says. The file is gone again when it is closed.
function Test-DirWritable {
    param([string]$Dir)
    $probe = Join-Path $Dir ('.sandbox-' + [guid]::NewGuid().ToString('N'))
    try {
        $made = [System.IO.FileStream]::new($probe, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None, 1, [System.IO.FileOptions]::DeleteOnClose)
        $made.Dispose()
        return $true
    } catch { return $false }
}

# A directory by the name its last link leads to, for telling whether two
# names are one directory.
function Get-RealDir {
    param([string]$Dir)
    try {
        $full = [System.IO.Path]::GetFullPath($Dir)
        $item = [System.IO.DirectoryInfo]::new($full)
        $end = $item.ResolveLinkTarget($true)
        if ($end) { $full = $end.FullName }
        return $full.TrimEnd('\', '/')
    } catch { return $Dir }
}

# The launcher that a typed name runs, when it is not the one this install
# wrote: the first directory on PATH that holds one, the .ps1 or the .cmd, if
# that is another directory than the install's. '' when the install's own is
# found first, or none is on PATH at all.
#
# Somebody who installed with -Prefix, and upgraded once with the plain
# command of a release that did not remember that directory, has the old
# launcher where PATH finds it first and a manifest that names the usual
# directory: the name typed runs the old one, whatever is installed here.
function Get-OtherLauncher {
    $mine = Get-RealDir $script:BinDirPath
    foreach ($dir in @("$([Environment]::GetEnvironmentVariable('PATH'))" -split [System.IO.Path]::PathSeparator)) {
        if (-not $dir) { continue }
        $found = ''
        foreach ($ext in @('.ps1', '.cmd')) {
            try { $file = [System.IO.Path]::Combine($dir, $script:LauncherName + $ext) } catch { continue }
            if (-not $found -and [System.IO.File]::Exists($file)) { $found = $file }
        }
        if (-not $found) { continue }
        if ((Get-RealDir $dir) -eq $mine) { return '' }
        return $found
    }
    return ''
}

function Write-Manifest {
    param([hashtable]$Extra = @{})
    $lines = @(
        "schema=1"
        "agent=$script:Agent"
        "installer_version=$script:InstallerVersion"
        "installed_at=$(Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ')"
        "src_dir=$script:SrcDirPath"
        "dockerfile=$(Join-Path $script:SrcDirPath 'Dockerfile')"
        "dockerfile_sha=$(Get-FileSha (Join-Path $script:SrcDirPath 'Dockerfile'))"
        "launcher=$(Join-Path $script:BinDirPath ($script:LauncherName + '.ps1'))"
        "launcher_sha=$(Get-FileSha (Join-Path $script:BinDirPath ($script:LauncherName + '.ps1')))"
        "bin_dir=$script:BinDirPath"
        "image=$script:Image"
        "apptainer=$(if ($script:WithApptainer) { '1' } else { '' })"
    )
    foreach ($k in $Extra.Keys) { $lines += "$k=$($Extra[$k])" }
    Write-AtomicText (Get-ManifestPath) ($lines -join "`n")
}

# ---- PATH -----------------------------------------------------------------

function Get-UserPath {
    if ($env:SANDBOX_FAKE_USERPATH_FILE) {
        if (Test-Path -LiteralPath $env:SANDBOX_FAKE_USERPATH_FILE) {
            return (Get-Content -Raw -LiteralPath $env:SANDBOX_FAKE_USERPATH_FILE).Trim()
        }
        return ''
    }
    try { return [Environment]::GetEnvironmentVariable('Path', 'User') } catch { return '' }
}

function Set-UserPath {
    param([string]$Value)
    if ($env:SANDBOX_FAKE_USERPATH_FILE) {
        Set-Content -LiteralPath $env:SANDBOX_FAKE_USERPATH_FILE -Value $Value -NoNewline
        return $true
    }
    try { [Environment]::SetEnvironmentVariable('Path', $Value, 'User'); return $true }
    catch { return $false }
}

function Add-ToUserPath {
    param([string]$Dir)

    # Whether the launcher is runnable by name in THIS session is a separate
    # question from whether the persisted user PATH already lists it — and it is
    # the one that decides if the caller needs telling. Installing the second
    # agent finds the persisted PATH already correct and writes nothing, and
    # the launcher is still not runnable here.
    if ((($env:Path -split ';') -notcontains $Dir)) {
        $script:PathNeedsReload = $true
        $script:PathExportLine  = '$env:Path = "$env:Path;' + $Dir + '"'
    }

    $current = Get-UserPath
    if ($null -eq $current) { $current = '' }
    $entries = $current -split ';' | Where-Object { $_ -ne '' }
    if ($entries -contains $Dir) { Info "$Dir is already on your PATH"; return }
    if ($script:NoPathEdit) { Warn "$Dir is not on PATH and -NoPathEdit was given"; return }
    $new = if ($current.TrimEnd(';') -eq '') { $Dir } else { $current.TrimEnd(';') + ';' + $Dir }
    if (-not (Set-UserPath $new)) {
        Warn "could not update your user PATH automatically; add $Dir by hand"
        return
    }
    $env:Path = "$env:Path;$Dir"
    Ok "added $Dir to your user PATH (new terminals pick it up automatically)"
    $script:PathWasEdited = $true
}

# ---- asset installation ---------------------------------------------------

# Never destroys local edits: a file whose hash differs from what the manifest
# recorded is backed up before being replaced.
function Install-Asset {
    param([string]$Path, [string]$Content, [string]$RecordedKey)
    $new = Get-AssetSha $Content
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $cur = Get-FileSha $Path
        if ($cur -eq $new -and -not $script:Force) {
            Info "$(Split-Path -Leaf $Path) is already current"
            return 'unchanged'
        }
        $recorded = Get-ManifestValue $RecordedKey ''
        if ($recorded -and $recorded -ne $cur) {
            $bak = Backup-File $Path
            Warn "$Path was modified locally — your version is saved as $(Split-Path -Leaf $bak)"
            Write-AtomicText $Path $Content
            Ok "updated $Path"
            return 'replaced'
        }
        Write-AtomicText $Path $Content
        Ok "updated $Path"
        return 'updated'
    }
    Write-AtomicText $Path $Content
    Ok "wrote $Path"
    return 'created'
}

function Install-AssetIfAbsent {
    param([string]$Path, [string]$Content)
    if ((Test-Path -LiteralPath $Path -PathType Leaf) -and -not $script:Force) {
        Info "keeping your $(Split-Path -Leaf $Path)"
        return 'kept'
    }
    if ((Test-Path -LiteralPath $Path -PathType Leaf) -and (Get-FileSha $Path) -ne (Get-AssetSha $Content)) {
        $bak = Backup-File $Path
        Warn "$Path was modified locally — your version is saved as $(Split-Path -Leaf $bak)"
    }
    Write-AtomicText $Path $Content
    Ok "wrote $Path"
    return 'created'
}

# ---- build ----------------------------------------------------------------

# -Runtime names the container runtime to set up. The bash installer has
# three (docker, apptainer, all); Apptainer does not run on Windows, so here
# `docker` is the same as leaving the option out, and the other two stop
# before anything is installed and say where Apptainer can be used. Without
# the option at all, someone following the README from PowerShell would get
# "A parameter cannot be found that matches parameter name 'Runtime'", which
# reads like a broken installer.
function Assert-Runtime {
    param([string]$Name, [bool]$Given)
    # -Runtime '' is a runtime that was named, and names none: refused, as the
    # other installer refuses --runtime=, and not taken for "none was named".
    if ($Given -and -not $Name) {
        Oops '-Runtime needs a name: docker'
        Say '-Runtime takes docker, which is the only runtime on native Windows.'
        Say '(apptainer and all are for the bash installer, on Linux or under WSL2.)'
        Stop-Installer 64
    }
    if (-not $Name -or $Name -ceq 'docker') { return }
    if ($Name -ceq 'apptainer' -or $Name -ceq 'all') {
        Oops "The Apptainer runtime needs Linux or WSL2: -Runtime $Name cannot be used from PowerShell."
        Say ''
        Say 'Apptainer does not run on native Windows. Under WSL2 it does: install the'
        Say 'sandbox there with the bash installer (see WINDOWS.md):'
        Say "  curl -fsSL $script:RawBase/install/$script:Agent.sh | bash -s -- --runtime $Name"
        Say ''
        Say 'That is not -WithApptainer, which is for this installer: it puts Apptainer'
        Say 'inside the Docker image, so that the agent can run it in a session.'
        Say ''
        Say 'Nothing was installed. Leave -Runtime out to set the sandbox up with Docker here.'
        # As the bash installer answers a runtime that is not installed.
        Stop-Installer 10
    }
    Oops "unknown runtime: $Name"
    Say '-Runtime takes docker, which is the only runtime on native Windows.'
    Say '(apptainer and all are for the bash installer, on Linux or under WSL2.)'
    Stop-Installer 64
}

# Apptainer is an opt-in part of the image (-WithApptainer). Re-running the
# installer is the upgrade path and is normally done with no switches at all,
# so the choice has to outlive the run that made it: a switch wins, and without
# one the manifest's record of the last install does.
function Resolve-Apptainer {
    param([bool]$With, [bool]$Without)
    if ($With -and $Without) { Fail '-WithApptainer and -WithoutApptainer were both given; pick one' 64 }
    if ($With) { return $true }
    if ($Without) { return $false }
    return (Get-ManifestValue 'apptainer' '') -eq '1'
}

function Test-ImageCurrent {
    param([string]$WantSha)
    if (-not (Test-DockerImage $script:Image)) { return $false }
    if ((Get-ImageLabel $script:Image 'sandbox.dockerfile_sha') -ne $WantSha) { return $false }
    $want = if ($script:WithApptainer) { '1' } else { '' }
    return (Get-ImageLabel $script:Image 'sandbox.apptainer') -eq $want
}

# The system in an image is as old as its base: base_is_old and BASE_MAX_DAYS in
# the bash installer say why, and when.
$script:BaseMaxDays = 30
function Test-BaseOld {
    param([string]$Fetched)
    $days = Get-DaysSince $Fetched
    return ($days -eq '' -or [long]$days -gt $script:BaseMaxDays)
}

function Get-ImageId {
    $id = (& docker image inspect -f '{{.Id}}' $script:Image 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return '' }
    return $id
}

# The mirror of drop_replaced_image.
function Remove-ReplacedImage {
    param([string]$OldId)
    if (-not $OldId -or $OldId -eq (Get-ImageId)) { return }
    $names = (& docker image inspect -f '{{len .RepoTags}}' $OldId 2>$null | Out-String).Trim()
    if ($names -ne '0') { return }
    & docker image rm $OldId 2>&1 | Out-Null
}

# What the names of the images ours are built on stand for at the registry now: the
# mirror of current_bases, and '' where that cannot be asked.
function Get-CurrentBases {
    $all = foreach ($b in @('node:24-slim', 'docker:29-cli')) {
        $digest = & docker buildx imagetools inspect $b 2>$null | Select-String '^Digest: *(\S+)' | Select-Object -First 1
        if (-not $digest) { return '' }
        "$b@$($digest.Matches[0].Groups[1].Value)"
    }
    return ($all -join ' ')
}

function Invoke-Build {
    param([string[]]$ExtraArgs = @())
    $onlyAge = $false
    $wantSha = Get-FileSha (Join-Path $script:SrcDirPath 'Dockerfile')

    if ($script:NoBuild) { Warn "-NoBuild given; skipping docker build"; return }
    $base = Get-ImageLabel $script:Image 'sandbox.base_fetched'
    if ((Test-ImageCurrent $wantSha) -and -not $script:Force -and -not $script:ForceBuild) {
        if (-not (Test-BaseOld $base)) {
            Info "image $script:Image is up to date"
            return
        }
        $onlyAge = $true
    }
    if (-not (Test-DockerImage $script:Image)) {
        Step "Building $script:Image for the first time — this can take a few minutes"
    } elseif ($script:ForceBuild) {
        Step "Rebuilding $script:Image`: $script:ForceBuildReason — this can take a few minutes"
    } elseif ($script:WithApptainer -and -not (Get-ImageLabel $script:Image 'sandbox.apptainer')) {
        Step "Rebuilding $script:Image`: adding Apptainer — this can take a few minutes"
    } elseif (-not $script:WithApptainer -and (Get-ImageLabel $script:Image 'sandbox.apptainer')) {
        Step "Rebuilding $script:Image`: removing Apptainer — this can take a few minutes"
    } elseif ($onlyAge) {
        Step "Rebuilding $script:Image for a newer system (the one in it: $(Get-AgeText (Get-DaysSince $base))) — this can take a few minutes"
    } else {
        Step "Rebuilding $script:Image — this can take a few minutes"
    }

    $fetch = @()
    if ($script:Force) { $fetch = @('--pull', '--no-cache') }
    elseif (Test-BaseOld $base) { $fetch = @('--pull') }
    if ($fetch.Count -gt 0) {
        $base = "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
        $images = Get-CurrentBases
    } else {
        $images = Get-ImageLabel $script:Image 'sandbox.base_images'
    }
    $oldId = Get-ImageId

    $buildArgs = @('build') + $fetch + @(
        '--label', "sandbox.dockerfile_sha=$wantSha",
        '--label', "sandbox.installer_version=$script:InstallerVersion",
        '--label', "sandbox.base_fetched=$base",
        '--label', "sandbox.base_images=$images"
    ) + @(Get-BaseArgs $images)
    if ($script:WithApptainer) {
        $buildArgs += @('--build-arg', 'WITH_APPTAINER=1', '--label', 'sandbox.apptainer=1')
    }
    $buildArgs += $ExtraArgs + @('-t', $script:Image, $script:SrcDirPath)

    # The build stream is progress, not data: routed to stderr like every other
    # diagnostic here, so the success stream stays free for -PrintPath. Write-Host
    # would not do — with stdout redirected the host writes it there anyway.
    & docker @buildArgs | ForEach-Object { [Console]::Error.WriteLine($_) }
    if ($LASTEXITCODE -ne 0 -and $onlyAge) {
        Warn 'could not fetch a newer system for the image; the one you have is kept, and works as before. The next update tries again.'
        return
    }
    if ($LASTEXITCODE -ne 0) {
        Oops "docker build failed (exit $LASTEXITCODE)"
        Remedy @(
            "Read the error above — usually a transient network failure or a full disk",
            "Re-run this installer to try again",
            "If it persists, open an issue at $script:RepoUrl/issues"
        )
        Stop-Installer 1
    }
    Ok "built $script:Image"
    Remove-ReplacedImage $oldId
}

# ---- confirmation ---------------------------------------------------------

function Confirm-Action {
    param([string]$Prompt)
    if ($script:Yes) { return $true }
    if ([Console]::IsInputRedirected) {
        Oops $Prompt
        Info "Not running interactively — re-run with -Yes to confirm."
        return $false
    }
    $reply = Read-Host "$Prompt [y/N]"
    return $reply -match '^(y|yes)$'
}

# ---- update check ---------------------------------------------------------

function Get-LatestVersion {
    if ($env:SANDBOX_FAKE_UPSTREAM -eq 'fail') { return '' }
    if ($env:SANDBOX_FAKE_UPSTREAM) { return $env:SANDBOX_FAKE_UPSTREAM }
    try {
        $v = (Invoke-RestMethod -Uri "$script:RawBase/VERSION" -TimeoutSec 5 -ErrorAction Stop)
        return ("$v".Trim() -split "`n")[0].Trim()
    } catch { return '' }
}


# ---- agent hooks (no-ops; the agent section below replaces what it needs) --

function Invoke-AgentPreBuild { }
function Invoke-AgentPostBuild { }
function Show-AgentCheckExtra { }
function Remove-AgentExtra { }
function Get-AgentBuildArgs { return @() }

# Step 0 of every agent's next-steps block: printed whenever the launcher is
# not runnable by name in the session that ran the installer.
function Write-PathStep {
    if (-not $script:PathNeedsReload) { return }
    Say "  0. Make $script:LauncherName runnable in this terminal:"
    Say "       $script:PathExportLine"
    if ($script:PathWasEdited) { Say '     New terminals pick it up automatically.' }
    Say ''
}

# The success stream's only job. Every diagnostic here goes to Write-Host or
# the error stream, so -PrintPath can hand the caller a line to apply to its
# own session:
#
#   & ([scriptblock]::Create((irm .../claude.ps1))) -PrintPath | iex
#
# Unlike the shell installers this needs an explicit switch: PowerShell's
# success stream reaches `| iex` without the process's stdout ever being
# redirected, so there is no "am I being captured" test to key off.
function Write-PathCommand {
    if (-not $script:PrintPath) { return }
    if (-not $script:PathExportLine) { return }
    Write-Output $script:PathExportLine
}

# ---- usage ----------------------------------------------------------------

function Show-Usage {
    Write-Host @"
$script:AgentName sandbox installer (v$script:InstallerVersion)

Installs a Docker sandbox for running $script:AgentName in full-autonomy mode,
where the only host path the agent can see is the directory you launch it from.
Needs PowerShell $script:MinPowerShell or later (pwsh), to install and to run.

Usage
  irm $script:RawBase/install/$script:Agent.ps1 | iex

  # with options, since a piped script cannot take arguments directly:
  & ([scriptblock]::Create((irm $script:RawBase/install/$script:Agent.ps1))) -Check

Options
  -Check         Report what is installed and whether it is current; change nothing
  -Force         Reinstall/rebuild even when everything looks current
  -Uninstall     Remove the launcher, Dockerfile and image (volumes/auth survive)
  -Purge         With -Uninstall, also delete the named volumes (destroys auth)
                 (after an -Uninstall that kept them, too)
  -Prefix DIR    Directory for the launcher (default: <home>\bin;
                 remembered on later runs)
  -SrcDir DIR    Directory for the Dockerfile (default: <home>\$script:Agent-sandbox;
                 remembered on later runs)
  -NoBuild       Install the files but skip the docker build
  -Runtime NAME  The container runtime: docker, the only one on native
                 Windows. (apptainer is for Linux and WSL2: see WINDOWS.md)
  -WithApptainer     Put Apptainer in the image, for --sandbox-apptainer
                     (about 200 MB; remembered on later runs)
  -WithoutApptainer  Take it back out
  -NoPathEdit    Never touch your user PATH
  -PrintPath     Print this session's PATH command to the success stream, so
                 piping the installer into iex makes the launcher runnable now
  -Yes           Assume yes for confirmations
  -Quiet         Only warnings and errors
  -Version       Print the installer version
  -Help          This message

Re-running the install command is the upgrade path: it rewrites only what
changed and rebuilds the image only when the Dockerfile changed.
"@
}

# ---- modes ----------------------------------------------------------------

# Not Invoke-Install: the file's last line is Invoke-Installer, and a download
# cut a few bytes short would end in the name of this function, which would
# then run without the check of the PowerShell it is running under. No
# function here may have a name that the last line begins with.
function Install-Sandbox {
    Assert-Windows
    Assert-Wsl2
    Assert-Programs
    Assert-Docker

    Step "Installing the $script:AgentName sandbox (v$script:InstallerVersion)"
    $wasInstalled = Test-Installed
    if ($wasInstalled) {
        $prev = Get-ManifestValue 'installer_version' 'unknown'
        if ($prev -eq $script:InstallerVersion) { Info "already at v$prev — checking that everything matches" }
        else { Info "upgrading from v$prev to v$script:InstallerVersion" }
    }

    Install-Asset (Join-Path $script:SrcDirPath 'Dockerfile') $AssetDockerfile 'dockerfile_sha' | Out-Null
    Install-Asset (Join-Path $script:BinDirPath "$script:LauncherName.ps1") (Get-LauncherText) 'launcher_sha' | Out-Null
    Install-Asset (Join-Path $script:BinDirPath "$script:LauncherName.cmd") $AssetShim 'shim_sha' | Out-Null
    Add-ToUserPath $script:BinDirPath

    Invoke-AgentPreBuild
    Invoke-Build -ExtraArgs (Get-AgentBuildArgs)
    foreach ($v in $script:VolumeBasenames) { New-DockerVolume "$v-$(Get-VolumeUser)" }
    Invoke-AgentPostBuild

    Write-Manifest @{ shim_sha = (Get-FileSha (Join-Path $script:BinDirPath "$script:LauncherName.cmd")) }
    Say ''
    Step 'Done.'
    # First-run instructions are for a first run.
    if ($wasInstalled) {
        Say "  $script:AgentName sandbox is at v$script:InstallerVersion."
        Say "  $script:LauncherName --sandbox-doctor    to confirm image, volumes and versions"
        Say ''
        Write-PathStep
    } else {
        Show-NextSteps
    }
    # Last, where it is read: the launcher that was just written is not the
    # one the name runs.
    $other = Get-OtherLauncher
    if ($other) {
        Warn "$other comes first on PATH, and is not the launcher this install wrote:"
        Warn "  typing $script:LauncherName runs it. Remove it, or put $script:BinDirPath ahead of it on PATH."
    }
    Write-PathCommand
}

function Invoke-Check {
    $rc = 0
    Write-Host "$script:AgentName sandbox — status"
    Write-Host "  installer version   $script:InstallerVersion"
    if (-not (Test-Installed)) {
        Write-Host "  state               not installed"
        Write-Host ''
        Write-Host "Install with:  irm $script:RawBase/install/$script:Agent.ps1 | iex"
        return 1
    }
    Write-Host "  installed version   $(Get-ManifestValue 'installer_version' 'unknown')"
    Write-Host "  installed at        $(Get-ManifestValue 'installed_at' 'unknown')"

    $df = Join-Path $script:SrcDirPath 'Dockerfile'
    if (Test-Path -LiteralPath $df) {
        $cur = Get-FileSha $df
        if ($cur -eq (Get-AssetSha $AssetDockerfile)) { Write-Host "  Dockerfile          current ($df)" }
        elseif ($cur -eq (Get-ManifestValue 'dockerfile_sha' '')) { Write-Host "  Dockerfile          stale — re-run the installer"; $rc = 1 }
        else { Write-Host "  Dockerfile          locally modified ($df)"; $rc = 1 }
    } else { Write-Host "  Dockerfile          missing"; $rc = 1 }

    $lp = Join-Path $script:BinDirPath "$script:LauncherName.ps1"
    if (Test-Path -LiteralPath $lp) {
        if ((Get-FileSha $lp) -eq (Get-AssetSha (Get-LauncherText))) { Write-Host "  launcher            current ($lp)" }
        else { Write-Host "  launcher            out of date ($lp)"; $rc = 1 }
    } else { Write-Host "  launcher            missing"; $rc = 1 }

    $shim = Join-Path $script:BinDirPath "$script:LauncherName.cmd"
    if (Test-Path -LiteralPath $shim) { Write-Host "  cmd shim            present" }
    else { Write-Host "  cmd shim            missing"; $rc = 1 }

    $userPath = Get-UserPath
    if ($userPath -and (($userPath -split ';') -contains $script:BinDirPath)) { Write-Host "  PATH                ok" }
    else { Write-Host "  PATH                $script:BinDirPath is not on your user PATH"; $rc = 1 }
    $other = Get-OtherLauncher
    if ($other) { Write-Host "  launcher on PATH    $other comes first, and is not the one installed: typing $script:LauncherName runs it"; $rc = 1 }

    $batch = $false
    foreach ($name in @('docker', 'git', 'gh')) {
        $file = Get-BatchFile $name
        if ($file) { Write-Host ("  {0,-19} a batch file ({1}): the launcher refuses one" -f $name, $file); $rc = 1; $batch = $true }
    }
    # And the report ends here: what follows would run docker, and one of
    # these is not run, by this either.
    if ($batch) { return 1 }
    if (-not (Test-HaveCommand 'docker')) { Write-Host "  docker              not installed"; return 1 }
    & docker info 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "  docker              installed but unreachable"; return 1 }
    Write-Host "  docker              ok"

    if (Test-DockerImage $script:Image) {
        if (Test-ImageCurrent (Get-FileSha $df)) { Write-Host "  image               current ($script:Image)" }
        else { Write-Host "  image               needs rebuild ($script:Image)"; $rc = 1 }
        $base = Get-ImageLabel $script:Image 'sandbox.base_fetched'
        Write-Host "  image system        $(Get-AgeText (Get-DaysSince $base))$(if (Test-BaseOld $base) { ' (an update fetches it again)' })"
        if (Get-ImageLabel $script:Image 'sandbox.apptainer') { Write-Host "  Apptainer           in the image" }
        else { Write-Host "  Apptainer           not in the image (-WithApptainer adds it)" }
    } else { Write-Host "  image               missing ($script:Image)"; $rc = 1 }

    foreach ($v in $script:VolumeBasenames) {
        $vol = "$v-$(Get-VolumeUser)"
        if (Test-DockerVolume $vol) { Write-Host "  volume $vol present" }
        else { Write-Host "  volume $vol missing"; $rc = 1 }
    }
    foreach ($vol in @(Get-ProfileVolumes)) { Write-Host "  login profile       $vol" }

    Show-AgentCheckExtra

    $latest = Get-LatestVersion
    if ($latest) {
        if ((Compare-SandboxVersion $latest $script:InstallerVersion) -gt 0) { Write-Host "  upstream            v$latest available"; $rc = 1 }
        else { Write-Host "  upstream            latest" }
    }

    if ($rc -ne 0) {
        Write-Host ''
        Write-Host "Re-run the installer to bring everything up to date:"
        Write-Host "  irm $script:RawBase/install/$script:Agent.ps1 | iex"
    }
    return $rc
}

# This user's volumes that are there, the login profiles' included, by their
# names alone. State is 0 when Docker said which there are, else the code the
# installer ends with for a docker that is missing or silent.
#
# One question of Docker, whose answer is the list. Asked first whether it is
# there and then for the list, a Docker that went away in between had no
# volumes.
function Find-PurgeVolumes {
    if (-not (Test-HaveCommand 'docker')) { return @{ State = $script:ExitMissingDocker; Volumes = @() } }
    $out = (& docker volume ls -q 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { return @{ State = $script:ExitDockerUnreachable; Volumes = @(); Said = $out } }
    $all = @($out -split "`n" | ForEach-Object { "$_".Trim() })
    $own = @($script:VolumeBasenames | ForEach-Object { "$_-$(Get-VolumeUser)" } | Where-Object { $all -ccontains $_ })
    $own += @(Select-ProfileVolumes $all)
    return @{ State = 0; Volumes = $own }
}

# The volumes a purge is about to delete, as they are shown before the
# question. Not through Say, which -Quiet shuts: the question must not be
# asked of nothing, nor the volumes go unnamed with -Yes.
function Show-PurgeVolumes {
    param([string[]]$Volumes)
    foreach ($vol in $Volumes) { [Console]::Error.WriteLine("    $vol") }
}

# Delete them. Only after the question.
function Remove-PurgeVolumes {
    param([string[]]$Volumes)
    foreach ($vol in $Volumes) {
        & docker volume rm $vol 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Ok "removed volume $vol"; continue }
        # Not removed, or not there to begin with: the install's own two are
        # named without having been looked for. Docker's list says which, and
        # one that does not come is a Docker that went away in between. A
        # login is not passed over because one question of it went wrong.
        $out = (& docker volume ls -q 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) { Warn "could not remove volume ${vol}: Docker does not answer any more" }
        elseif (@($out -split "`n" | ForEach-Object { "$_".Trim() }) -ccontains $vol) { Warn "could not remove volume $vol" }
    }
}

# A purge that cannot reach the Docker the logins are in. $Found is
# Find-PurgeVolumes' answer. Said before anything is removed: a purge that
# takes the install away and leaves the credentials reads as one that worked.
function Stop-PurgeWithoutDocker {
    param([hashtable]$Found)
    Oops "-Purge cannot reach Docker, and your $script:AgentName login is in Docker's volumes."
    if ($Found.State -eq $script:ExitMissingDocker) {
        [Console]::Error.WriteLine('There is no `docker` on PATH.')
    } else {
        [Console]::Error.WriteLine((($Found.Said.Trim() -split "`n" | Select-Object -Last 3) -join "`n"))
    }
    [Console]::Error.WriteLine('Nothing was removed.')
    Remedy @(
        'Start Docker Desktop, and check with:  docker info',
        'Run the same command again',
        'If Docker is gone from this machine for good: -Uninstall without -Purge removes the rest'
    )
    Stop-Installer $Found.State
}

# -Uninstall -Purge where no install is recorded: after an -Uninstall that
# kept the logins, say. They are found by their names, which are this user's
# alone, and nothing but logins is touched: with no record, whose a launcher
# or an image is cannot be told.
function Invoke-PurgeUnrecorded {
    Say "$script:AgentName sandbox is not installed."
    $found = Find-PurgeVolumes
    if ($found.State -eq $script:ExitMissingDocker) {
        Say "There is no ``docker`` on PATH, so no login was looked for in Docker's volumes."
        return
    }
    if ($found.State -ne 0) {
        Oops "Docker does not answer, so no login was looked for in its volumes."
        [Console]::Error.WriteLine('Start Docker Desktop and run the same command again.')
        Stop-Installer $found.State
    }
    $purgeVols = @($found.Volumes)
    if ($purgeVols.Count -eq 0) {
        Say 'No login was found. Nothing to do.'
        return
    }
    Warn "-Purge will delete these volumes, your $script:AgentName login included:"
    Show-PurgeVolumes $purgeVols
    [Console]::Error.WriteLine('  (WSL can share this Docker: a sandbox there, under the same user name, uses them too)')
    if (Confirm-Action 'Delete them?') { Remove-PurgeVolumes $purgeVols } else { Say 'Nothing was deleted.' }
}

function Invoke-Uninstall {
    if (-not (Test-Installed)) {
        if ($script:Purge) { Invoke-PurgeUnrecorded; return }
        Say "$script:AgentName sandbox is not installed. Nothing to do."
        return
    }
    # Found before anything is removed, so that a purge which cannot be done
    # is refused while the install is whole.
    if ($script:Purge) {
        $found = Find-PurgeVolumes
        if ($found.State -ne 0) { Stop-PurgeWithoutDocker $found }
    }
    Step "Removing the $script:AgentName sandbox"

    # Not from a directory that stands in for one the manifest names by a
    # relative name (Get-InstallDir): the image and the manifest go, and the
    # files stay where that install put them, wherever that was.
    $files = @()
    if ($script:UnknownDirs -notcontains 'bin_dir') {
        $files += @((Join-Path $script:BinDirPath "$script:LauncherName.ps1"),
                    (Join-Path $script:BinDirPath "$script:LauncherName.cmd"))
    }
    if ($script:UnknownDirs -notcontains 'src_dir') { $files += @(Join-Path $script:SrcDirPath 'Dockerfile') }
    foreach ($f in $files) {
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force; Ok "removed $f" }
    }
    if ($script:UnknownDirs -notcontains 'src_dir') { Remove-AgentExtra }

    if ((Test-HaveCommand 'docker') -and (Test-DockerImage $script:Image)) {
        & docker image rm $script:Image 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Ok "removed image $script:Image" }
        else { Warn "could not remove image $script:Image (a container may still be using it)" }
    }

    if ($script:Purge) {
        Say ''
        # Every login goes, the --sandbox-profile ones included: a credential
        # left behind in a volume nothing lists any more is the worst outcome.
        # The install's own two are named whether they are there or not.
        $purgeVols = @($script:VolumeBasenames | ForEach-Object { "$_-$(Get-VolumeUser)" })
        $purgeVols += @($found.Volumes | Where-Object { $purgeVols -cnotcontains $_ })
        Warn "-Purge will delete these volumes, including your $script:AgentName login:"
        Show-PurgeVolumes $purgeVols
        if (Confirm-Action 'Delete them?') { Remove-PurgeVolumes $purgeVols } else { Say 'Volumes kept.' }
    } else {
        Info 'volumes kept (your login survives); pass -Purge to delete them'
    }

    Remove-Item -LiteralPath (Get-ManifestPath) -Force
    Ok "removed $(Get-ManifestPath)"
}
