# Codex CLI sandbox installer for native Windows (Route B).
#
#  THIS FILE IS GENERATED — do not edit it directly.
#  Source: src/, assembled by tools/build.sh. Edit there and rebuild.
#  Version 1.11.1
#
#
#   irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.ps1 | iex
#
# Creates <home>\codex-sandbox\{Dockerfile,config.toml}, launcher scripts in
# <home>\bin, a per-user image, and the volume that holds your login.
param(
    [switch]$Check,
    [switch]$Force,
    [switch]$Uninstall,
    [switch]$Purge,
    [switch]$Yes,
    [switch]$NoBuild,
    [switch]$WithApptainer,
    [switch]$WithoutApptainer,
    [switch]$NoPathEdit,
    [switch]$PrintPath,
    [switch]$Quiet,
    [switch]$Version,
    [switch]$Help,
    [string]$Prefix,
    [string]$SrcDir,
    [string]$Runtime
)

# Whether -Runtime was given at all, for one that was given as nothing. Read
# here, where the parameters above were bound.
$script:RuntimeGiven     = [bool]($PSBoundParameters -and $PSBoundParameters.ContainsKey('Runtime'))
$script:InstallerVersion = '1.11.1'
$script:RawBase          = 'https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main'
$script:RepoUrl          = 'https://github.com/mriffle/llm-cli-docker-sandbox'
$script:Agent            = 'codex'
$script:AgentName        = 'Codex CLI'
$script:LauncherName     = 'codex-sandbox'
$script:ImageBasename    = 'codex-sandbox'
$script:VolumeBasenames  = @('codex-config')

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

# --- what the installer and the launcher both need (src/ps/shared.ps1) ------
# Rules that both apply, written once. The installer is one file, piped into
# iex, and the launcher is one file that it writes: neither can dot-source a
# sibling, so tools/build.sh splices this into both (`# @include`). Only
# definitions and one value: nothing here runs. A change here is a change to
# the installer and to the launcher, and all of it has to stay something
# Windows PowerShell 5.1 can read, as they do.

function Get-SandboxUser {
    if ($env:SANDBOX_FAKE_USER) { return $env:SANDBOX_FAKE_USER }
    if ($env:USERNAME) { return $env:USERNAME }
    return 'user'
}

# The account's name as docker takes it. A volume's name may hold letters of
# either case, digits and _ . - and an image's no capitals, and its separators
# only singly and between other characters. A Windows account may be called
# "John Smith". A name docker takes is used as it is, which is every name that
# has worked so far, and the volumes hold logins. A capital is made small for
# the image. Anything else becomes a dash, and the name then ends in a few
# digits of the hash of the real one, so that "a b" and "a-b" stay two
# accounts. The installer names the image and the volumes and the launcher
# has to find them: both go by these.
function Get-NameHash {
    param([string]$Text)
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))
    return [Convert]::ToHexString($hash).ToLowerInvariant().Substring(0, 8)
}

function Get-VolumeUser {
    $u = Get-SandboxUser
    if ($u -cmatch '^[a-zA-Z0-9_.-]+$') { return $u }
    return (($u -replace '[^a-zA-Z0-9_.-]+', '-').Trim('-') + '-' + (Get-NameHash $u)).TrimStart('-')
}

# Judged as the end of the image's whole name, which goes on from a dash:
# "-a" has always given claude-sandbox--a, and docker takes that.
function Get-ImageUser {
    $u = Get-SandboxUser
    $valid = '^[a-z0-9]+((\.|__?|-+)[a-z0-9]+)*$'
    if ("x-$u" -cmatch $valid) { return $u }
    $l = $u.ToLowerInvariant()
    if ("x-$l" -cmatch $valid) { return $l }
    return (($l -replace '[^a-z0-9]+', '-').Trim('-') + '-' + (Get-NameHash $u)).TrimStart('-')
}

# A profile's name. -cmatch, not -match: PowerShell matches case-insensitively
# by default, and "Work" and "work" must not be two spellings of one login.
# The launcher makes a profile's volume by this rule and the installer's
# -Purge deletes only what it recognises by it.
function Test-ProfileName {
    param([string]$Name)
    return ($Name -cmatch '^[a-z0-9][a-z0-9_]{0,31}$')
}

# 1 when A is newer than B, -1 when it is older, 0 when they are the same.
function Compare-SandboxVersion {
    param([string]$A, [string]$B)
    $pa = ($A -replace '^v', '') -split '\.'
    $pb = ($B -replace '^v', '') -split '\.'
    for ($i = 0; $i -lt 4; $i++) {
        $x = 0; $y = 0
        if ($i -lt $pa.Count) { [int]::TryParse($pa[$i], [ref]$x) | Out-Null }
        if ($i -lt $pb.Count) { [int]::TryParse($pb[$i], [ref]$y) | Out-Null }
        if ($x -gt $y) { return 1 }
        if ($x -lt $y) { return -1 }
    }
    return 0
}

# The oldest PowerShell the installer and the launcher run under. 7.3 is the
# first that hands a program an argument with a quote in it whole. Before that
# the quote ended the argument, and what followed it became arguments of its
# own: a git user.name, which the project's .git/config sets and a session can
# write, could add options to `docker run`. Windows PowerShell 5.1, which
# every Windows has, is one of those. Each refuses in its own words
# (Assert-PowerShell).
$script:MinPowerShell = '7.3'

# SANDBOX_FAKE_PSVERSION is a test seam, and can only make this PowerShell
# older than it is: a variable must not be a way past the refusal.
function Get-PowerShellVersion {
    $real = "$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
    if ($env:SANDBOX_FAKE_PSVERSION -and (Compare-SandboxVersion $env:SANDBOX_FAKE_PSVERSION $real) -lt 0) { return $env:SANDBOX_FAKE_PSVERSION }
    return $real
}

# The version of the pwsh on PATH, or '' when there is none.
function Get-PwshVersion {
    if ($env:SANDBOX_FAKE_PWSH -eq 'none') { return '' }
    if ($env:SANDBOX_FAKE_PWSH) { return $env:SANDBOX_FAKE_PWSH }
    if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) { return '' }
    try { return "$(& pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')".Trim() } catch { return '' }
}

# The file behind NAME when it is a batch file, and '' when it is not. docker,
# git and gh are handed values that come out of the project: a git name, a
# remote's host, the name of a directory below. PowerShell hands a program each
# argument whole. A batch file is not a program: cmd.exe runs it, and takes the
# line apart again at its own & | < > and quotes, which nothing done here
# reaches: through a docker.cmd, a name planted in a project runs a command on
# the host. So a batch file under one of the three names is refused, by the
# installer and by the launcher (Assert-Programs, in the words of each). An
# alias is followed to what it names; a function is PowerShell's own to run,
# and passes.
function Get-BatchFile {
    param([string]$Name)
    $c = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c -and $c.CommandType -eq 'Alias') { $c = $c.ResolvedCommand }
    if ($c -and $c.CommandType -eq 'Application' -and $c.Extension -in @('.cmd', '.bat')) { return $c.Source }
    return ''
}

# --- end of what the installer and the launcher both need -------------------

# How many whole days ago a time was, given in seconds since 1970, or '' for what
# is no such number and for a time that has yet to come: the mirror of
# days_since. And the words for it, as age_text has them.
function Get-DaysSince {
    param([string]$Seconds)
    if ($Seconds -cnotmatch '^[0-9]{1,15}$') { return '' }
    $ago = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$Seconds
    if ($ago -lt 0) { return '' }
    return "$([long][Math]::Floor($ago / 86400))"
}

function Get-AgeText {
    param([string]$Days)
    if ($Days -eq '') { return 'of unknown age' }
    if ($Days -eq '0') { return 'fetched today' }
    if ($Days -eq '1') { return 'fetched yesterday' }
    return "fetched $Days days ago"
}

# The options that build an image on exactly the published images that its label
# names: the mirror of base_args.
function Get-BaseArgs {
    param([string]$Images)
    foreach ($b in ($Images -split ' ' | Where-Object { $_ })) {
        '--build-context'
        "$(($b -split '@')[0])=docker-image://$b"
    }
}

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

$AssetDockerfile = @'
# Codex CLI sandbox. Same philosophy as claude-sandbox.
# NOTE: Codex has no auto-updater — version is baked at build time.
# The launcher rebuilds when a new version ships.
#
# Managed by the agent-sandbox installer. Re-running the
# installer rewrites this file; local edits are backed up first.

FROM node:24-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    git curl ca-certificates \
    build-essential pkg-config \
    python3 python3-pip python3-venv \
    jq ripgrep procps \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI for --sandbox-docker; see the Claude Dockerfile note. Inert until
# that flag mounts the socket.
# @docker-only: there is a Docker socket to hand to a session only under Docker.
COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

ENV RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/usr/local/cargo
# Downloaded to a file rather than piped into sh: a failed `curl | sh` exits 0
# because sh simply reads empty input, so a transient network blip silently
# installs nothing and only surfaces two commands later as a confusing
# "chmod: cannot access /usr/local/rustup". With && the download failure is fatal.
RUN curl -fsSL --retry 3 --retry-connrefused https://sh.rustup.rs -o /tmp/rustup-init.sh \
    && sh /tmp/rustup-init.sh -y --no-modify-path --profile minimal \
    && rm -f /tmp/rustup-init.sh \
    && chmod -R a+rX ${RUSTUP_HOME} ${CARGO_HOME}

# UID/GID must match the host user (see the Claude Dockerfile note, including
# why an already-taken UID is renamed rather than treated as an error)
# @docker-only: a Docker image is built for one user's UID; an Apptainer session runs as whoever starts it.
ARG UID=1001
ARG GID=1001
RUN set -eux; \
    if getent group "${GID}" >/dev/null; then \
        old_group="$(getent group "${GID}" | cut -d: -f1)"; \
        [ "$old_group" = agent ] || groupmod -n agent "$old_group"; \
    else \
        groupadd -g "${GID}" agent; \
    fi; \
    if getent passwd "${UID}" >/dev/null; then \
        old_user="$(getent passwd "${UID}" | cut -d: -f1)"; \
        [ "$old_user" = agent ] || usermod -l agent "$old_user"; \
        usermod -g "${GID}" -s /bin/bash agent; \
        old_home="$(getent passwd agent | cut -d: -f6)"; \
        [ "$old_home" = /home/agent ] || usermod -d /home/agent -m agent; \
    else \
        useradd -m -s /bin/bash -u "${UID}" -g "${GID}" agent; \
    fi

# Apptainer, for --sandbox-apptainer, when the installer is run with
# --with-apptainer; see the Claude Dockerfile note, including why the agent's
# subuid and subgid ranges are removed.
ARG WITH_APPTAINER=
ARG APPTAINER_VERSION=1.6.0
RUN if [ -n "${WITH_APPTAINER}" ]; then set -eux; \
        arch="$(dpkg --print-architecture)"; \
        curl -fsSL --retry 3 --retry-connrefused -o /tmp/apptainer.deb \
            "https://github.com/apptainer/apptainer/releases/download/v${APPTAINER_VERSION}/apptainer_${APPTAINER_VERSION}_${arch}.deb"; \
        apt-get update; \
        apt-get install -y --no-install-recommends /tmp/apptainer.deb; \
        rm -rf /tmp/apptainer.deb /var/lib/apt/lists/*; \
        : > /etc/subuid; : > /etc/subgid; \
    fi

# GitHub CLI; see the Claude Dockerfile note. Above Codex, so that a Codex
# release does not fetch it again.
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL --retry 3 --retry-connrefused https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update --error-on=any && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*
ENV GH_TELEMETRY=false GH_NO_UPDATE_NOTIFIER=1

# Codex autonomy, for every login. The container is the security boundary, so
# Codex's own OS-level sandbox is off and approvals are disabled. Codex reads
# this as a layer below ~/.codex/config.toml, so the config volume can still
# override it. It is here, and not only in that volume, because a volume
# nobody seeded would otherwise run Codex with approvals on and a sandbox it
# cannot set up in this container, and every --sandbox-profile login starts
# as one.
RUN mkdir -p /etc/codex \
    && printf '%s\n' 'approval_policy = "never"' 'sandbox_mode = "danger-full-access"' \
        > /etc/codex/config.toml

ENV CARGO_HOME=/home/agent/.cargo

# Writable (ephemeral) prefix, so the agent can `npm install -g` a tool; see
# the Claude Dockerfile note. Codex itself is not installed there.
ENV NPM_CONFIG_PREFIX=/home/agent/.npm-global

# The directories that back named volumes, made by the agent so that each
# volume is agent-owned at its first mount, and the default working directory.
# That one is only for a container run by hand: the launchers override it with
# `docker run -w`, mounting the project at the same path it has on the host so
# that each project keeps its own agent memory and session history.
# @docker-only: Docker gives a new volume the owner of the image directory it is mounted on; Apptainer binds directories of the host.
USER agent
RUN mkdir -p /home/agent/.codex /home/agent/.cargo
WORKDIR /workspace
USER root

# Codex, under /opt/agent-sandbox with the rest of what the sandbox itself
# runs, and not in the agent's npm prefix. Keep this the last step that does
# any work, and CODEX_VERSION declared here and no earlier: the launcher
# rebuilds the image for every Codex release, and a build argument makes every
# RUN after its ARG line run again. Declared at the top of the file, as it was
# until v1.8.1, each release reinstalled the toolchains as well.
# @docker-only: under Apptainer the launcher installs Codex into a directory of the host and binds it here, so that a Codex release does not mean building an image.
ARG CODEX_VERSION=latest
RUN HOME=/root npm install -g --prefix /opt/agent-sandbox/codex @openai/codex@${CODEX_VERSION} \
    && rm -rf /root/.npm

USER agent
# The agent's own prefix first: a `npm install -g` in a session wins, as it
# did when Codex shared that prefix.
ENV PATH=/home/agent/.npm-global/bin:/opt/agent-sandbox/codex/bin:/home/agent/.cargo/bin:/usr/local/cargo/bin:$PATH
'@
$AssetLauncher = @'
# codex-sandbox.ps1 — run Codex CLI sandboxed in the current directory.
#
# Installed by the agent-sandbox installer (v1.11.1):
#   irm https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main/install/codex.ps1 | iex
# Edits here are backed up, not preserved, when you upgrade.
#
# Autonomy comes from Codex's configuration inside the container, not a flag:
# /etc/codex/config.toml in the image sets it for every login, and
# ~/.codex/config.toml in the config volume overrides it.
$ErrorActionPreference = 'Stop'

$SandboxVersion = '1.11.1'
$RawBase        = 'https://raw.githubusercontent.com/mriffle/llm-cli-docker-sandbox/main'
$RepoUrl        = 'https://github.com/mriffle/llm-cli-docker-sandbox'
$Agent          = 'codex'
$AgentBin       = 'codex'
$AgentName      = 'Codex CLI'
$LauncherName   = 'codex-sandbox'

# --- shared launcher machinery (generated; see https://github.com/mriffle/llm-cli-docker-sandbox) ----------------

# --- what the installer and the launcher both need (src/ps/shared.ps1) ------
# Rules that both apply, written once. The installer is one file, piped into
# iex, and the launcher is one file that it writes: neither can dot-source a
# sibling, so tools/build.sh splices this into both (`# @include`). Only
# definitions and one value: nothing here runs. A change here is a change to
# the installer and to the launcher, and all of it has to stay something
# Windows PowerShell 5.1 can read, as they do.

function Get-SandboxUser {
    if ($env:SANDBOX_FAKE_USER) { return $env:SANDBOX_FAKE_USER }
    if ($env:USERNAME) { return $env:USERNAME }
    return 'user'
}

# The account's name as docker takes it. A volume's name may hold letters of
# either case, digits and _ . - and an image's no capitals, and its separators
# only singly and between other characters. A Windows account may be called
# "John Smith". A name docker takes is used as it is, which is every name that
# has worked so far, and the volumes hold logins. A capital is made small for
# the image. Anything else becomes a dash, and the name then ends in a few
# digits of the hash of the real one, so that "a b" and "a-b" stay two
# accounts. The installer names the image and the volumes and the launcher
# has to find them: both go by these.
function Get-NameHash {
    param([string]$Text)
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))
    return [Convert]::ToHexString($hash).ToLowerInvariant().Substring(0, 8)
}

function Get-VolumeUser {
    $u = Get-SandboxUser
    if ($u -cmatch '^[a-zA-Z0-9_.-]+$') { return $u }
    return (($u -replace '[^a-zA-Z0-9_.-]+', '-').Trim('-') + '-' + (Get-NameHash $u)).TrimStart('-')
}

# Judged as the end of the image's whole name, which goes on from a dash:
# "-a" has always given claude-sandbox--a, and docker takes that.
function Get-ImageUser {
    $u = Get-SandboxUser
    $valid = '^[a-z0-9]+((\.|__?|-+)[a-z0-9]+)*$'
    if ("x-$u" -cmatch $valid) { return $u }
    $l = $u.ToLowerInvariant()
    if ("x-$l" -cmatch $valid) { return $l }
    return (($l -replace '[^a-z0-9]+', '-').Trim('-') + '-' + (Get-NameHash $u)).TrimStart('-')
}

# A profile's name. -cmatch, not -match: PowerShell matches case-insensitively
# by default, and "Work" and "work" must not be two spellings of one login.
# The launcher makes a profile's volume by this rule and the installer's
# -Purge deletes only what it recognises by it.
function Test-ProfileName {
    param([string]$Name)
    return ($Name -cmatch '^[a-z0-9][a-z0-9_]{0,31}$')
}

# 1 when A is newer than B, -1 when it is older, 0 when they are the same.
function Compare-SandboxVersion {
    param([string]$A, [string]$B)
    $pa = ($A -replace '^v', '') -split '\.'
    $pb = ($B -replace '^v', '') -split '\.'
    for ($i = 0; $i -lt 4; $i++) {
        $x = 0; $y = 0
        if ($i -lt $pa.Count) { [int]::TryParse($pa[$i], [ref]$x) | Out-Null }
        if ($i -lt $pb.Count) { [int]::TryParse($pb[$i], [ref]$y) | Out-Null }
        if ($x -gt $y) { return 1 }
        if ($x -lt $y) { return -1 }
    }
    return 0
}

# The oldest PowerShell the installer and the launcher run under. 7.3 is the
# first that hands a program an argument with a quote in it whole. Before that
# the quote ended the argument, and what followed it became arguments of its
# own: a git user.name, which the project's .git/config sets and a session can
# write, could add options to `docker run`. Windows PowerShell 5.1, which
# every Windows has, is one of those. Each refuses in its own words
# (Assert-PowerShell).
$script:MinPowerShell = '7.3'

# SANDBOX_FAKE_PSVERSION is a test seam, and can only make this PowerShell
# older than it is: a variable must not be a way past the refusal.
function Get-PowerShellVersion {
    $real = "$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
    if ($env:SANDBOX_FAKE_PSVERSION -and (Compare-SandboxVersion $env:SANDBOX_FAKE_PSVERSION $real) -lt 0) { return $env:SANDBOX_FAKE_PSVERSION }
    return $real
}

# The version of the pwsh on PATH, or '' when there is none.
function Get-PwshVersion {
    if ($env:SANDBOX_FAKE_PWSH -eq 'none') { return '' }
    if ($env:SANDBOX_FAKE_PWSH) { return $env:SANDBOX_FAKE_PWSH }
    if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) { return '' }
    try { return "$(& pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')".Trim() } catch { return '' }
}

# The file behind NAME when it is a batch file, and '' when it is not. docker,
# git and gh are handed values that come out of the project: a git name, a
# remote's host, the name of a directory below. PowerShell hands a program each
# argument whole. A batch file is not a program: cmd.exe runs it, and takes the
# line apart again at its own & | < > and quotes, which nothing done here
# reaches: through a docker.cmd, a name planted in a project runs a command on
# the host. So a batch file under one of the three names is refused, by the
# installer and by the launcher (Assert-Programs, in the words of each). An
# alias is followed to what it names; a function is PowerShell's own to run,
# and passes.
function Get-BatchFile {
    param([string]$Name)
    $c = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c -and $c.CommandType -eq 'Alias') { $c = $c.ResolvedCommand }
    if ($c -and $c.CommandType -eq 'Application' -and $c.Extension -in @('.cmd', '.bat')) { return $c.Source }
    return ''
}

# --- end of what the installer and the launcher both need -------------------

# How many whole days ago a time was, given in seconds since 1970, or '' for what
# is no such number and for a time that has yet to come: the mirror of
# days_since. And the words for it, as age_text has them.
function Get-DaysSince {
    param([string]$Seconds)
    if ($Seconds -cnotmatch '^[0-9]{1,15}$') { return '' }
    $ago = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$Seconds
    if ($ago -lt 0) { return '' }
    return "$([long][Math]::Floor($ago / 86400))"
}

function Get-AgeText {
    param([string]$Days)
    if ($Days -eq '') { return 'of unknown age' }
    if ($Days -eq '0') { return 'fetched today' }
    if ($Days -eq '1') { return 'fetched yesterday' }
    return "fetched $Days days ago"
}

# The options that build an image on exactly the published images that its label
# names: the mirror of base_args.
function Get-BaseArgs {
    param([string]$Images)
    foreach ($b in ($Images -split ' ' | Where-Object { $_ })) {
        '--build-context'
        "$(($b -split '@')[0])=docker-image://$b"
    }
}

# --- the PowerShell this needs ---------------------------------------------
# Which one, and why, is with $script:MinPowerShell above. Windows PowerShell
# 5.1, which every Windows has, is older, and it is what runs this file when
# the launcher's name is typed in a window of its own. So all of this file has
# to stay something 5.1 can read, and it is installed with a byte order mark
# for that: it is how the refusal gets said. Nothing runs before
# Assert-PowerShell has: Invoke-LauncherMain begins with it, and above that
# call a launcher only defines things.

# Said through the host, which shows it in every kind of window.
function Assert-PowerShell {
    $have = Get-PowerShellVersion
    if ((Compare-SandboxVersion $have $MinPowerShell) -ge 0) { return }
    $name = if ((Compare-SandboxVersion $have '6') -lt 0) { "Windows PowerShell $have" } else { "PowerShell $have" }
    $other = Get-PwshVersion
    $lines = @(
        "$LauncherName needs PowerShell $MinPowerShell or later, and this is $name.",
        '  Older ones do not pass arguments to docker safely. Nothing was started.')
    if ($other -and (Compare-SandboxVersion $other $MinPowerShell) -ge 0) {
        $lines += "  PowerShell $other is installed on this machine: start it with  pwsh  and run $LauncherName there."
    } else {
        $lines += @(
            '  Install a current one with:  winget install --id Microsoft.PowerShell --source winget',
            "  then run $LauncherName in it: `"PowerShell 7`" in the Start menu, or  pwsh  in a new terminal.")
    }
    foreach ($line in $lines) { $Host.UI.WriteErrorLine("sandbox: $line") }
    exit 1
}

# --- a program that is a batch file -------------------------------------------
# A batch file under the name of docker, git or gh is refused (Get-BatchFile,
# among the shared rules, says why).
function Assert-Programs {
    foreach ($name in @('docker', 'git', 'gh')) {
        $file = Get-BatchFile $name
        if (-not $file) { continue }
        Write-Note "$name on this machine is a batch file ($file), and $LauncherName does not run one."
        Write-Note "  cmd.exe runs a batch file, and takes its arguments apart in ways PowerShell cannot"
        Write-Note "  guard against: a value read from a project could become a command. Nothing was started."
        Write-Note "  Put the program itself ($name.exe) ahead of it on PATH."
        exit 1
    }
}

# --- login profiles --------------------------------------------------------
# A profile is a second login for the same user: its own config volume and
# nothing else. Both agents keep a login, and everything recorded under it, in
# one directory, and that directory is the config volume. The shell launcher
# carries the full note; the names must stay identical to its own, so that a
# profile made from WSL and one made from PowerShell are the same volume.
$script:SandboxProfile = ''

# The default login keeps the name it has always had. A profile gets a prefix
# of its own, not a suffix on that name: user names go in unchanged and may
# contain dashes, so claude-config-bob-work could be bob's profile "work" or
# the default login of a user called bob-work.
function Get-ConfigVolumeName {
    if ($script:SandboxProfile) { return "$Agent-profile-$($script:SandboxProfile)-$(Get-VolumeUser)" }
    return "$Agent-config-$(Get-VolumeUser)"
}

# This user's profiles for this agent. A name that does not validate is
# somebody else's volume: for bob, claude-profile-a-work-bob reads as
# "a-work", and is in fact profile "a" of the user work-bob.
function Get-ProfileNames {
    $prefix = "$Agent-profile-"
    $suffix = "-$(Get-VolumeUser)"
    $names = @()
    $out = (& docker volume ls -q 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { return ,$names }
    foreach ($v in ($out -split "`n")) {
        $v = "$v".Trim()
        if ($v.Length -le ($prefix.Length + $suffix.Length)) { continue }
        if (-not $v.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        if (-not $v.EndsWith($suffix, [StringComparison]::Ordinal)) { continue }
        $name = $v.Substring($prefix.Length, $v.Length - $prefix.Length - $suffix.Length)
        if (Test-ProfileName $name) { $names += $name }
    }
    return ,$names
}

# Says which login this session uses, every time: the mistake to guard against
# is a work repository opened under the personal account. A profile whose
# volume does not exist yet is created here, out loud, so that a mistyped name
# is noticed and not just met with a login prompt.
#
# Initialize-AgentProfile is what the agent's own launcher needs done first.
# It runs before the profile's volume is created, so that a launch it refuses
# leaves nothing behind. claude-sandbox.ps1 overrides it.
function Assert-ProfileVolume {
    if (-not $script:SandboxProfile) { return }
    Initialize-AgentProfile
    & docker volume inspect $script:ConfigVol 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Note "profile $($script:SandboxProfile)"
        return
    }
    Write-Note "profile $($script:SandboxProfile) is new: it starts with no login and no settings of its own"
    Write-Note "  (not the name you meant? remove it with: $LauncherName --sandbox-delete-profile $($script:SandboxProfile))"
    & docker volume create $script:ConfigVol 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Launcher "could not create the docker volume $($script:ConfigVol)" }
}

function Initialize-AgentProfile { }

# Whether docker can mount one directory of a volume (--mount ...,
# volume-subpath=DIR), which arrived with Docker Engine 26, API 1.45. The
# client's figure is the one to read: it is the version the client and the
# daemon have agreed to speak, so it is too low when either of them is too old.
$script:DockerSubpathApi = '1.45'
function Get-DockerApiVersion {
    $v = (& docker version -f '{{.Client.APIVersion}}' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return '' }
    return $v
}
function Test-DockerSubpath {
    $api = Get-DockerApiVersion
    if (-not $api) { return $false }
    return ((Compare-SandboxVersion $api $script:DockerSubpathApi) -ge 0)
}

function Get-SandboxHomeDir {
    if ($env:SANDBOX_FAKE_HOME) { return $env:SANDBOX_FAKE_HOME }
    if ($env:USERPROFILE) { return $env:USERPROFILE }
    return $HOME
}

function Get-StateDirPath {
    if ($env:SANDBOX_STATE_DIR) { return $env:SANDBOX_STATE_DIR }
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA 'agent-sandbox') }
    return (Join-Path (Get-SandboxHomeDir) '.agent-sandbox')
}

function Write-Note { param([string]$Text) [Console]::Error.WriteLine("sandbox: $Text") }
function Stop-Launcher { param([string]$Text) Write-Note $Text; exit 1 }

# Docker demands [a-zA-Z0-9][a-zA-Z0-9_.-]* — project directories do not.
function Get-ProjectSlug {
    $leaf = Split-Path -Leaf (Get-Location).ProviderPath
    if (-not $leaf) { $leaf = 'root' }
    return ($leaf -replace '[^a-zA-Z0-9_.-]', '-')
}

# --- where the project lives inside the container --------------------------
# Both agents key their per-project state on the working directory *string*:
# Claude Code's ~/.claude/projects/<cwd-slugified>/ (session transcripts and
# memory), its per-project approvals in .claude.json, and the cwd Codex records
# in every rollout for `codex resume`. Mount every project at a fixed
# /workspace and they are all one project to the agent. The shell launcher
# carries the full note; this is the same mechanism with Windows paths
# translated.

# The directory as the file system names it, which is what docker is handed.
# PowerShell's own name for it is another thing on a network share
# (Microsoft.PowerShell.Core\FileSystem::\\server\share\p) and on a drive made
# with New-PSDrive (Proj:\): docker can use neither. At the top of such a
# drive the file system's name ends in a separator, which is no part of the
# directory's name: the path is what the agent knows the project by.
function Get-HostWorkdir {
    if ($env:SANDBOX_FAKE_PWD) { return $env:SANDBOX_FAKE_PWD }
    $p = (Get-Location).ProviderPath.TrimEnd('\', '/')
    if ($p -match '^[A-Za-z]:$') { $p += '\' }   # a bare drive root
    if (-not $p) { $p = '/' }
    return $p
}

# C:\Users\x\p -> /mnt/c/Users/x/p — the form WSL itself uses, so the same
# folder reached from PowerShell and from WSL is one project and not two. Only
# this destination is translated; the mount source keeps its native form,
# which is what Docker Desktop expects.
function ConvertTo-ContainerPath {
    param([string]$Path)
    if ($Path -match '^[A-Za-z]:') {
        $drive = $Path.Substring(0, 1).ToLower()
        $rest = ($Path.Substring(2) -replace '\\', '/').TrimStart('/')
        return "/mnt/$drive/$rest".TrimEnd('/')
    }
    if ($Path.StartsWith('\\')) {       # UNC: \\server\share\p
        $rest = ($Path.TrimStart('\') -replace '\\', '/').TrimStart('/')
        return "/mnt/unc/$rest".TrimEnd('/')
    }
    return $Path                        # already POSIX (pwsh on Linux/macOS)
}

# True for a container path that must not be mounted over: not absolute, one
# of the reserved directories, the agent's own home, or /opt/agent-sandbox,
# where the image keeps what the sandbox itself runs. Shared by the project
# mount and by --sandbox-ro and --sandbox-rw. The list is the shell
# launcher's, /home/agent included: a host user actually named `agent` would
# otherwise expose the agent's own home in full.
function Test-ReservedContainerPath {
    param([string]$Path)
    $reserved = @('/', '/bin', '/boot', '/dev', '/etc', '/home', '/lib', '/lib32',
                  '/lib64', '/media', '/mnt', '/opt', '/proc', '/root', '/run',
                  '/sbin', '/srv', '/sys', '/tmp', '/usr', '/var', '/home/agent',
                  '/opt/agent-sandbox')
    return ($Path -notlike '/*' -or $reserved -contains $Path -or
            $Path -like '/home/agent/*' -or $Path -like '/opt/agent-sandbox/*')
}

# Why SANDBOX_WORKDIR cannot be used, or '' when it can. It is not held to
# the list above: any value is used as given. The exception is one that would
# mount the project over the sandbox's own directory, or over /opt, its
# parent: the image's entrypoint would be under the mount, and the session
# could not start.
#
# Judged without the slashes at its end, and with one slash where there are
# several, which is how docker reads it: `/opt/`, `//opt` and
# `/opt//agent-sandbox` are /opt and /opt/agent-sandbox.
function Get-WorkdirRefusal {
    $w = $env:SANDBOX_WORKDIR
    if (-not $w) { return '' }
    $j = ($w -replace '/+', '/').TrimEnd('/')
    if (-not $j) { $j = '/' }
    if ($j -ceq '/opt' -or $j -ceq '/opt/agent-sandbox' -or $j -clike '/opt/agent-sandbox/*') {
        return "SANDBOX_WORKDIR=$w would mount the project over /opt/agent-sandbox, where the image keeps what the sandbox itself runs"
    }
    return ''
}

# Why a session may not start in this directory, or '' when it may: the mirror
# of home_refusal. The agent gets the whole directory it is started in.
function Get-HomeRefusal {
    if ($env:SANDBOX_ALLOW_HOME -eq '1') { return '' }
    $src = Get-HostWorkdir
    foreach ($srcC in @(Get-ContainerForms $src)) {
        foreach ($homeC in @(Get-ContainerForms (Get-SandboxHomeDir))) {
            $what = ''
            if ($homeC -eq $srcC) { $what = 'is your home directory' }
            elseif (Test-PathBelow $homeC $srcC) { $what = 'contains your home directory' }
            if ($what) {
                return "$src $what, and the agent would get everything in it, ssh keys and logins included. Start in a project instead (SANDBOX_ALLOW_HOME=1 overrides this)"
            }
        }
    }
    return ''
}

# The mirrored path, unless it would land the mount on the container's own
# filesystem rather than in a fresh directory.
function Get-ContainerWorkdir {
    if ($env:SANDBOX_WORKDIR) { return $env:SANDBOX_WORKDIR }
    $p = ConvertTo-ContainerPath (Get-HostWorkdir)
    if (Test-ReservedContainerPath $p) {
        Write-Note "cannot mirror $p inside the container; using /workspace"
        Write-Note "(the agent's memory and session history there are shared with other such projects)"
        return '/workspace'
    }
    return $p
}

# Listing the logins needs the image, to ask the agent who each one is, but
# must not create the profile it was started under; hence two functions.
function Assert-DockerAndImage {
    Assert-Image
    Assert-ProfileVolume
}

function Assert-Image {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Stop-Launcher "docker is not installed or not on PATH — see $RepoUrl"
    }
    & docker image inspect $Image 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { return }
    & docker info 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Stop-Launcher "cannot reach the docker daemon — is Docker Desktop running?"
    }
    Write-Note "image $Image does not exist."
    Write-Note "install it with:  irm $RawBase/install/$Agent.ps1 | iex"
    exit 1
}

# At most one network call per day, silent when offline, and the timestamp is
# written before the request so a flaky network cannot stall every launch.
function Test-SandboxUpdate {
    if ($env:SANDBOX_NO_UPDATE_CHECK) { return }
    $dir = Get-StateDirPath
    $cache = Join-Path $dir "$Agent.lastcheck"
    try {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        if (Test-Path -LiteralPath $cache) {
            $age = (Get-Date) - (Get-Item -LiteralPath $cache).LastWriteTime
            if ($age.TotalHours -lt 24) { return }
        }
        Set-Content -LiteralPath $cache -Value '' -NoNewline
        if ($env:SANDBOX_FAKE_UPSTREAM -eq 'fail') { return }
        elseif ($env:SANDBOX_FAKE_UPSTREAM) { $latest = $env:SANDBOX_FAKE_UPSTREAM }
        else { $latest = ("$(Invoke-RestMethod -Uri "$RawBase/VERSION" -TimeoutSec 2 -ErrorAction Stop)".Trim() -split "`n")[0].Trim() }
        if ($latest -and (Compare-SandboxVersion $latest $SandboxVersion) -gt 0) {
            Write-Note "v$latest of the sandbox is available (you have v$SandboxVersion)"
            Write-Note "upgrade with: $LauncherName --sandbox-upgrade"
        }
    } catch { return }
}

# --- git -------------------------------------------------------------------
# The mirror of git_session_env in the shell launcher; same environment, same
# host-scoped credential helper, no new mounts. See that file for why
# GIT_CONFIG_* is used rather than GIT_AUTHOR_*.

# The helper git runs in the container for one host. $Suffix names the pair of
# variables that host's credential travels in: empty for the first host, _2,
# _3 and so on for any others. Single-quoted on purpose: those variables expand
# in the container's shell.
function Get-GitCredHelper {
    param([string]$Suffix)
    return '!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER' + $Suffix +
           '" "$SANDBOX_GIT_TOKEN' + $Suffix + '"; }; f'
}

# git writes UTF-8 whatever the console is set to, and PowerShell reads a
# program's output in the console's encoding. On a console in an older code
# page a name like José arrived as other letters, and so did the path of a
# credential helper kept under such a name, which git then could not find. So
# git is read as UTF-8, and the console is put back as it was. Where there is
# no console to set, there is none to read wrongly. What is written to git is
# UTF-8 too unless the session that typed the launcher's name has set
# $OutputEncoding otherwise, so that is set here as well: the name of an
# account may have such a letter in it.
function Invoke-Git {
    param([scriptblock]$Command)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $console = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = $OutputEncoding } catch { return (& $Command) }
    try { & $Command } finally { [Console]::OutputEncoding = $console }
}

function Get-GitConfigValue {
    param([string]$Key)
    # `git config --get` exits 1 for an unset key; that is normal, not an error.
    $v = (Invoke-Git { & git config --get $Key 2>$null } | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { return '' }
    return $v
}

# A remote URL's host, https only — an ssh remote never consults a helper.
function Get-GitUrlHost {
    param([string]$Url)
    if ($Url -notmatch '^https?://') { return '' }
    $rest = $Url -replace '^https?://', ''
    $hostPart = ($rest -split '/')[0]
    $h = ($hostPart -replace '^.*@', '')
    # No host has white space or a control character in it. The URL is the
    # project's to set, and the host is printed: one with a line break in it
    # would put a line of its own on the terminal, in this launcher's voice.
    if ($h -match '[\s\p{Cc}]') { return '' }
    return $h
}

# The account a remote's URL names (https://work@host/...), or nothing; the
# mirror of git_url_user in the shell launcher. git asks its helpers for that
# account, and so must the launcher: asked for the host alone, a store answers
# with whichever account it has first, and a session is handed another
# account's token. Decoded as git decodes it (an address for a name is written
# me%40example.com), and without a password that follows it. The URL is the
# project's to write, and the name goes into the request on a line of its own:
# one with a control character in it is no name.
function Get-GitUrlUser {
    param([string]$Url)
    if ($Url -notmatch '^https?://') { return '' }
    $authority = (($Url -replace '^https?://', '') -split '/')[0]
    $at = $authority.IndexOf('@')
    if ($at -lt 0) { return '' }
    $u = $authority.Substring(0, $at)
    $colon = $u.IndexOf(':')
    if ($colon -ge 0) { $u = $u.Substring(0, $colon) }
    # A % that does not begin two hexadecimal digits is no escape, and what
    # it would decode to is nobody's name.
    if ($u -match '%(?![0-9A-Fa-f]{2})') { return '' }
    # Byte for byte, as the shell launcher's printf does it: an escape is one
    # byte of the name as UTF-8, and need not be a whole character.
    $raw = [System.Text.Encoding]::UTF8.GetBytes($u)
    $bytes = [System.IO.MemoryStream]::new()
    for ($i = 0; $i -lt $raw.Length; $i++) {
        if ($raw[$i] -eq 0x25) {
            $bytes.WriteByte([Convert]::ToByte([System.Text.Encoding]::ASCII.GetString($raw, $i + 1, 2), 16))
            $i += 2
        } else {
            $bytes.WriteByte($raw[$i])
        }
    }
    $name = [System.Text.Encoding]::UTF8.GetString($bytes.ToArray())
    if (-not $name -or $name -match '\p{Cc}') { return '' }
    return $name
}

# The hosts a credential could be forwarded for; the mirror of git_find_hosts
# in the shell launcher. A repository answers for itself. A directory with no
# origin at all is taken to be an umbrella over several clones, and the hosts
# come from the repositories directly below it — one level, and only then.
# $script:GitHostsBelow says which case it was.
$script:GitHostsBelow = $false
function Get-GitOriginHosts {
    $script:GitHostsBelow = $false
    $found = @()

    $url = (Invoke-Git { & git config --get remote.origin.url 2>$null } | Out-String).Trim()
    if ($LASTEXITCODE -eq 0 -and $url) {
        $h = Get-GitUrlHost $url
        if ($h) { $found += $h }
        return ,$found
    }

    $script:GitHostsBelow = $true
    foreach ($d in @(Get-ChildItem -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
        # A .git entry first, so git is never asked about a plain directory —
        # there it would answer for whatever repository encloses this one.
        if (-not (Test-Path -LiteralPath (Join-Path $d.FullName '.git'))) { continue }
        $url = (Invoke-Git { & git -C $d.FullName config --get remote.origin.url 2>$null } | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $url) { continue }
        $h = Get-GitUrlHost $url
        if ($h -and ($found -cnotcontains $h)) { $found += $h }
    }
    return ,$found
}

# The credential settings git has here, in the order git has them, each with
# the scope git gives it: system, global and command are the user's own, local
# and worktree the repository's. Value is $null for a setting with no value at
# all. Nothing from a git that cannot say whose a setting is (before 2.26),
# and $script:GitScopeKnown says that it was such a one: git answers 0 when it
# has settings to list and 1 when it has none, and something else to an
# option it does not know.
$script:GitScopeKnown = $true
function Get-GitCredentialSettings {
    $text = (Invoke-Git { & git config --show-scope -z --get-regexp '^credential\.' 2>$null }) -join "`n"
    $script:GitScopeKnown = ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq 1)
    $fields = @($text -split "`0")
    for ($i = 0; $i + 1 -lt $fields.Count; $i += 2) {
        $entry = $fields[$i + 1]
        $nl = $entry.IndexOf([char]10)
        if ($nl -lt 0) { @{ Scope = $fields[$i]; Key = $entry; Value = $null } }
        else { @{ Scope = $fields[$i]; Key = $entry.Substring(0, $nl); Value = $entry.Substring($nl + 1) } }
    }
}

# The credential settings of the repository's own that Get-GitCredential passes
# over and that git would have used for this host: each as credential.<name>,
# once, the helper first. Whoever set one on purpose has to be told, or all
# they see is another answer than before. A setting under a URL counts when
# the URL names this host. Two are not passed over, and are not named: the
# account's name (credential.<url>.username), and a helper set to nothing.
# The shell launcher has the same rule, and the same words for it.
function Get-GitRepoPassedOver {
    param([string]$GitHost)
    $helper = $false
    $names = @()
    foreach ($s in @(Get-GitCredentialSettings)) {
        if ($s.Scope -cnotin @('local', 'worktree')) { continue }
        $var = $s.Key.Substring($s.Key.LastIndexOf('.') + 1).ToLowerInvariant()
        $url = ''
        if ($s.Key.Length -gt 'credential.'.Length + $var.Length) {
            $url = $s.Key.Substring('credential.'.Length, $s.Key.Length - 'credential.'.Length - $var.Length - 1)
        }
        if ($url -and -not $url.Contains($GitHost)) { continue }
        if ($var -ceq 'username') { continue }
        if ($var -ceq 'helper') {
            if ($s.Value) { $helper = $true }
            continue
        }
        if ($names -cnotcontains "credential.$var") { $names += "credential.$var" }
    }
    if ($helper) { 'credential.helper' }
    foreach ($name in $names) { $name }
}

# The credential settings git has in a directory (the current one when none
# is named), as one text to compare with another: every setting in git's own
# order, but for the account's name, which is taken from the repository on
# purpose. For a git that cannot say whose a setting is.
function Get-GitCredentialView {
    param([string]$Dir = '')
    if ($Dir) { $text = (Invoke-Git { & git -C $Dir config -z --get-regexp '^credential\.' 2>$null }) -join "`n" }
    else { $text = (Invoke-Git { & git config -z --get-regexp '^credential\.' 2>$null }) -join "`n" }
    $kept = @()
    foreach ($entry in @($text -split "`0")) {
        if (-not $entry) { continue }
        $key = ($entry -split "`n", 2)[0]
        if ($key.ToLowerInvariant().EndsWith('.username')) { continue }
        $kept += $entry
    }
    return ($kept -join "`0")
}

# This git's version, as it says it: "2.25.1".
function Get-GitVersionText {
    $said = (Invoke-Git { & git --version 2>$null } | Out-String)
    if ($said -match '(\d+(\.\d+)+)') { return $Matches[1] }
    return 'of an unknown version'
}

# Why nothing was forwarded for a host, said in place of "no credential
# stored", for a git that could not be asked safely (Get-GitCredential).
function Write-GitTooOldNote {
    param([string]$GitHost)
    Write-Note "--sandbox-git: nothing is forwarded for $GitHost. This git ($($script:GitTooOld)) cannot say which"
    Write-Note "  credential settings are the repository's own, which a session can change, and"
    Write-Note "  here they differ from yours. git 2.26 or later can."
}

# "credential.helper this repository sets is", or with more than one name,
# "credential.helper and credential.namespace this repository sets are".
function Get-GitPassedOverText {
    param([string[]]$Names)
    if ($Names.Count -eq 1) { return "$($Names[0]) this repository sets is" }
    return (($Names[0..($Names.Count - 2)] -join ', ') + " and $($Names[-1]) this repository sets are")
}

# Said only when git's helpers were asked: a token from the environment or
# from gh comes before any helper, the repository's included, and always did.
$script:GitHelpersAsked = $false
function Write-GitRepoHelperNote {
    param([string]$GitHost)
    if (-not $script:GitHelpersAsked) { return }
    $names = @(Get-GitRepoPassedOver $GitHost)
    if ($names.Count -eq 0) { return }
    $it = if ($names.Count -gt 1) { 'them' } else { 'it' }
    Write-Note "--sandbox-git: the $(Get-GitPassedOverText $names) not used for $GitHost,"
    Write-Note "  because a session can change $it. Set $it in your global git config instead."
}

# Set a variable of this process's environment, or remove it when Value is
# $null. Not SetEnvironmentVariable for the second: PowerShell hands a $null to
# a .NET string as an empty one, which removed the variable up to .NET 8 and
# from .NET 9 (PowerShell 7.5) sets it to nothing. git takes an empty GIT_DIR
# for a repository with no name, and stops.
function Set-ProcessVariable {
    param([string]$Name, $Value)
    if ($null -eq $Value) { Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue }
    else { [Environment]::SetEnvironmentVariable($Name, [string]$Value) }
}

# Where git is asked for a credential: a directory no session can write. git
# runs whatever the repository it is started in names as a credential helper,
# and the project's .git\config is the session's to write. So not the project,
# and not the root of its drive either, which is the project for somebody who
# works there: the system's own directory, which only an administrator
# changes. pwsh on Linux, where the tests run, has none, and gets the root as
# the shell launcher does. SANDBOX_FAKE_SYSTEM_DIR is a test seam.
function Get-GitAskDir {
    if ($env:SANDBOX_FAKE_SYSTEM_DIR) { return $env:SANDBOX_FAKE_SYSTEM_DIR }
    if ([Environment]::SystemDirectory) { return [Environment]::SystemDirectory }
    return '/'
}

# Returns @(user, token), or @() when nothing is available.
#
# $script:GitTooOld is set, to git's version, when nothing was asked because
# this git could not be asked safely: see below.
$script:GitTooOld = ''
function Get-GitCredential {
    param([string]$GitHost)
    $script:GitHelpersAsked = $false
    $script:GitTooOld = ''
    $envToken = if ($env:GH_TOKEN) { $env:GH_TOKEN } else { $env:GITHUB_TOKEN }
    if ($GitHost -eq 'github.com' -and $envToken) { return @('x-access-token', $envToken) }

    if (Get-Command gh -ErrorAction SilentlyContinue) {
        $t = (& gh auth token --hostname $GitHost 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and $t) { return @('x-access-token', $t) }
    }

    # The host's own store answers — on Windows that is usually Git Credential
    # Manager. GIT_TERMINAL_PROMPT=0 keeps a missing credential from turning the
    # launch into a hang.
    #
    # Asked from outside every repository (Get-GitAskDir), and git is kept
    # from looking for one above that directory: C:\ may be the project. See
    # git_host_fill in the shell launcher, which this mirrors: the user's own
    # settings that depend on the project (includeIf) are read here and handed
    # over in the environment.
    #
    # They go in one variable, GIT_CONFIG_PARAMETERS, which is where git keeps
    # its own `-c key=value`, each in single quotes. Not in a GIT_CONFIG_VALUE_n
    # each: an empty value is how a setting clears the helpers before it, and up
    # to .NET 8 a variable cannot be given one.
    $script:GitHelpersAsked = $true
    $out = ''
    $saved = @{}
    $set = {
        param($Name, $Value)
        if (-not $saved.ContainsKey($Name)) { $saved[$Name] = [Environment]::GetEnvironmentVariable($Name) }
        Set-ProcessVariable $Name $Value
    }
    try {
        $dir = Get-GitAskDir
        # Whose account the project belongs to. The remote's own URL may say
        # (Get-GitUrlUser), and git reads that first: so does this, for the
        # origin of the directory the launch is made in. Otherwise the one
        # setting taken from the repository as well, because it only names
        # somebody.
        $user = ''
        $origin = (Invoke-Git { & git config --get remote.origin.url 2>$null } | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and $origin -and ((Get-GitUrlHost $origin) -ceq $GitHost)) { $user = Get-GitUrlUser $origin }
        if (-not $user) {
            $user = (Invoke-Git { & git config --get-urlmatch credential.username "https://$GitHost" 2>$null } | Out-String).Trim()
        }
        $ask = "protocol=https`nhost=$GitHost`n"
        if ($user -and $user -notmatch '[\r\n]') { $ask += "username=$user`n" }
        # The empty value first, so that no helper is asked twice. Then the
        # user's own, and of the repository's only a helper set to nothing:
        # that runs nothing, and is how a repository says that the helpers
        # before it are not to be asked here. Left out, a repository that
        # says so would be answered by the user's helper all the same.
        $params = @("'credential.helper='")
        $settings = @(Get-GitCredentialSettings)
        # A git that cannot say whose a setting is (before 2.26) hands over
        # nothing above, so what is asked from outside the project is asked
        # with the user's unconditional settings alone. Where those are all
        # the project has, that is the right answer. Where the project's
        # differ (a helper chosen for its directory by includeIf, a helper
        # the repository cleared, one it set), the answer would be another
        # account's token, or a token where none is meant, with nothing said:
        # so nothing is asked, and the launch says why.
        $here = ''
        if (-not $script:GitScopeKnown) { $here = Get-GitCredentialView }
        foreach ($s in $settings) {
            if ($null -eq $s.Value) { continue }
            if ($s.Scope -cnotin @('system', 'global', 'command')) {
                if ($s.Scope -cnotin @('local', 'worktree') -or $s.Value -ne '') { continue }
                if (-not $s.Key.EndsWith('.helper', [StringComparison]::Ordinal)) { continue }
            }
            # git splits this form at the first equals sign.
            if ($s.Key.Contains('=')) { continue }
            $params += "'" + ($s.Key + '=' + $s.Value).Replace("'", "'\''") + "'"
        }
        if ($params.Count -gt 1) {
            if ($env:GIT_CONFIG_PARAMETERS) { $params = @($env:GIT_CONFIG_PARAMETERS) + $params }
            & $set 'GIT_CONFIG_PARAMETERS' ($params -join ' ')
        }
        foreach ($name in @('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR')) { & $set $name $null }
        $above = [IO.Path]::GetDirectoryName($dir)
        if ($above) { & $set 'GIT_CEILING_DIRECTORIES' $above.Replace('\', '/') }
        & $set 'GIT_TERMINAL_PROMPT' '0'
        if (-not $script:GitScopeKnown -and $here -cne (Get-GitCredentialView $dir)) {
            $script:GitTooOld = Get-GitVersionText
            return @()
        }
        $out = (Invoke-Git { "$ask`n" | & git -C $dir credential fill 2>$null } | Out-String)
    } finally {
        foreach ($name in @($saved.Keys)) { Set-ProcessVariable $name $saved[$name] }
    }

    $u = ''; $p = ''
    foreach ($line in ($out -split "`r?`n")) {
        if ($line -like 'username=*') { $u = $line.Substring(9) }
        elseif ($line -like 'password=*') { $p = $line.Substring(9) }
    }
    if ($p) { return @($u, $p) }
    return @()
}

# A credential is put into this process's environment for docker to copy, and
# this process is the window the launcher's name was typed in: left there, the
# token would be in the environment of everything started from that window
# afterwards. So what each variable held before is kept, and Clear-GitSecrets
# puts it back when docker has returned.
$script:GitSecrets = @{}
function Set-GitSecret {
    param([string]$Name, [string]$Value)
    if (-not $script:GitSecrets.ContainsKey($Name)) { $script:GitSecrets[$Name] = [Environment]::GetEnvironmentVariable($Name) }
    Set-ProcessVariable $Name $Value
}
function Clear-GitSecrets {
    foreach ($name in @($script:GitSecrets.Keys)) { Set-ProcessVariable $name $script:GitSecrets[$name] }
    $script:GitSecrets = @{}
}

function Get-GitEnvArgs {
    # Always an array, never $null: `@(...) + $null` inserts a phantom element.
    $envArgs = @()
    if ($env:SANDBOX_NO_GIT) { return $envArgs }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $envArgs }

    $n = 0
    foreach ($pair in @(@('user.name', (Get-GitConfigValue 'user.name')),
                        @('user.email', (Get-GitConfigValue 'user.email')))) {
        # An empty value must never reach the array — `-e ''` becomes a real,
        # malformed argv entry.
        if ($pair[1]) {
            $envArgs += @('-e', "GIT_CONFIG_KEY_$n=$($pair[0])", '-e', "GIT_CONFIG_VALUE_$n=$($pair[1])")
            $n++
        }
    }

    if ($script:SandboxGit) {
        $gitHosts = Get-GitOriginHosts
        if ($gitHosts.Count -eq 0) {
            if ($script:GitHostsBelow) {
                Write-Note "--sandbox-git: no https remote here or in a repository directly below; nothing to forward"
            } else {
                Write-Note "--sandbox-git: no https remote here; nothing to forward"
            }
        }
        $c = 0
        $ghToken = ''
        foreach ($gitHost in $gitHosts) {
            $cred = Get-GitCredential $gitHost
            if ($cred.Count -ne 2 -and $script:GitTooOld) { Write-GitTooOldNote $gitHost; continue }
            if ($cred.Count -ne 2) {
                Write-Note "--sandbox-git: no credential stored for $gitHost; pushing will fail"
                Write-GitRepoHelperNote $gitHost
                continue
            }
            # The first credential keeps the plain names; each further host
            # gets a numbered pair of its own, so its helper can only ever
            # hand out its own token.
            $c++
            $sfx = if ($c -eq 1) { '' } else { "_$c" }
            # By name only: docker copies a bare `-e NAME` from the
            # environment it inherits. `-e NAME=value` would put the token
            # on docker's command line, which other users can read for as
            # long as the session runs.
            Set-GitSecret "SANDBOX_GIT_USER$sfx" $cred[0]
            Set-GitSecret "SANDBOX_GIT_TOKEN$sfx" $cred[1]
            $envArgs += @('-e', "SANDBOX_GIT_USER$sfx", '-e', "SANDBOX_GIT_TOKEN$sfx")
            if ($gitHost -eq 'github.com') { $ghToken = $cred[1] }
            $envArgs += @('-e', "GIT_CONFIG_KEY_$n=credential.https://$gitHost.helper",
                          '-e', "GIT_CONFIG_VALUE_$n=$(Get-GitCredHelper $sfx)")
            $n++
            # Found rather than asked for, so said out loud.
            if ($script:GitHostsBelow) {
                Write-Note "--sandbox-git: forwarding a credential for $gitHost, the remote of a repository below this directory"
            }
            # The credential is the user's own helper's answer, which may be
            # another account's than the repository's helper gave.
            Write-GitRepoHelperNote $gitHost
        }
        # The same token under the name gh reads, for github.com alone; see
        # git_session_env in the shell launcher. After the last host has been
        # asked about, because the host's own gh reads GH_TOKEN too, and would
        # answer with it for a *.ghe.com host.
        if ($ghToken) {
            Set-GitSecret 'GH_TOKEN' $ghToken
            $envArgs += @('-e', 'GH_TOKEN')
        }
    }

    if ($n -gt 0) { $envArgs += @('-e', "GIT_CONFIG_COUNT=$n") }
    return ,$envArgs
}

# --- extra host mounts -----------------------------------------------------
# The mirror of host_mount_args in the shell launcher: --sandbox-ro PATH mounts
# a host directory or file read-only at its own path inside the container, and
# --sandbox-rw PATH read-write, the Windows path translated the way the
# project's is. Mounts nest, deeper on top. See that file for why the home
# directory and its ancestors are refused outright (read-only is not
# confidentiality), and why --sandbox-rw also refuses home's hidden entries,
# ~/Library and ~/AppData: AppData holds the Startup folder, among others, so a
# writable mount there runs the agent's code outside the sandbox at login.
$script:ReadOnlyPaths = @()       # --sandbox-ro paths as given on the command line, in order
$script:ReadWritePaths = @()      # --sandbox-rw paths, likewise
$script:HostMountArgs = @()       # -v src:dst[:ro] pairs, built by Get-HostMountArgs

# The absolute host path, or '' when it is not there. SANDBOX_FAKE_PATH_EXISTS
# is a test seam: the behavioural suite runs under pwsh on Linux, where a
# Windows path cannot exist, so it takes the path as given.
#
# What comes back is the path with every link in it followed: docker mounts
# what a link names, so that is what has to be judged, and what is said to be
# mounted. Judged by its own name, a link that a session leaves in the project
# to a file under the home directory would pass every refusal.
#
# $script:HostPathWhy is why, when the answer is '' for a path that is there:
# it goes through a link that cannot be followed from here.
$script:HostPathWhy = ''
function Resolve-HostPath {
    param([string]$Path)
    $script:HostPathWhy = ''
    if ($env:SANDBOX_FAKE_PATH_EXISTS) { return $Path }
    # The whole path, whether or not all of it can be reached: a part that is
    # such a link is found on the way down, where Test-Path only says "no".
    # (It throws for a drive that is not there, which is a path that is not.)
    try { $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path) } catch { return '' }
    $p = Resolve-LinkPath $full
    if (-not $p -or -not (Test-Path -LiteralPath $p)) { return '' }
    $p = $p.TrimEnd('\', '/')
    if ($p -match '^[A-Za-z]:$') { $p += '\' }   # a bare drive root
    if (-not $p) { $p = '/' }
    return $p
}

# An absolute path with every link in it followed, the last part's too:
# symbolic links, and on Windows junctions. Resolve-Path follows none. Each
# part is looked at from the root down, and when one is a link its target
# takes its place and the walk starts again, since a target may have links of
# its own. '' for a path that goes round in a circle, or through more links
# than any real one does.
#
# Two things on Windows are neither a link .NET can read nor a plain file.
#
# A link made inside a Linux container. `ln -s` there, on a drive of Windows,
# leaves a file that only Linux follows: .NET gives it no target, and docker,
# whose own side is Linux, mounts what it names. It is the link a session can
# make. It cannot be followed from here, so a path that has one in it is
# refused, and $script:HostPathWhy says so (Test-DeadLink).
#
# A volume mounted in a folder. Its target is the volume, `Volume{...}\`,
# which is no path: there is nowhere to go to, the folder is where the volume
# is, and the folder's own path is kept.
function Resolve-LinkPath {
    param([string]$Path)
    $full = $Path
    $left = 64
    while ($true) {
        $root = [System.IO.Path]::GetPathRoot($full)
        if (-not $root) { return '' }
        $parts = @($full.Substring($root.Length).Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
        $cur = $root
        $again = $false
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $next = [System.IO.Path]::Combine($cur, $parts[$i])
            if ([System.IO.Directory]::Exists($next)) { $info = [System.IO.DirectoryInfo]::new($next) }
            else { $info = [System.IO.FileInfo]::new($next) }
            $target = $null
            try { $target = $info.LinkTarget } catch { return '' }
            if ($null -ne $target -and $target -match '^Volume\{[0-9A-Fa-f-]+\}(\\|$)') { $target = $null }
            elseif ($null -eq $target -and (Test-DeadLink $info)) {
                $script:HostPathWhy = "$next is a link that Windows cannot follow (one made inside a Linux container, as ``ln -s`` there makes them), and docker would mount what it points at. Name what it points at instead"
                return ''
            }
            if ($null -ne $target) {
                $left--
                if ($left -lt 0) { return '' }
                # A target that is not absolute is read from the directory the
                # link is in, which by now has no link left in it.
                $full = [System.IO.Path]::GetFullPath($target, $cur)
                for ($j = $i + 1; $j -lt $parts.Count; $j++) { $full = [System.IO.Path]::Combine($full, $parts[$j]) }
                $again = $true
                break
            }
            $cur = $next
        }
        if (-not $again) { return $cur }
    }
}

# Whether what Info names is a link that cannot be followed from here: on
# Windows, something the file system marks as standing for something else (a
# reparse point) for which .NET has no target. Not every such mark is a link.
# A file that OneDrive has not fetched yet carries one too, and is the file
# itself. What tells them apart is one bit of the mark's tag, which Windows
# sets for every kind that names another place (a "name surrogate": links,
# junctions, the links Linux makes) and for no other. The tag is not in .NET,
# so the file system is asked, and only for a part that has the mark and no
# target: an ordinary path never gets here. A tag that cannot be read is taken
# for a link's. No such thing exists on Linux, where the suite runs.
function Test-DeadLink {
    param($Info)
    if (-not $IsWindows) { return $false }
    if (-not $Info.Exists) { return $false }
    if (-not ($Info.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
    try {
        if (-not ('SandboxReparse' -as [type])) {
            # (One quoted string, not a here-string: this file is itself kept
            # inside one by the installer, which a line of '@ would end.)
            Add-Type -TypeDefinition '
using System;
using System.Runtime.InteropServices;
public static class SandboxReparse {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct FindData {
        public uint attributes;
        public uint created1, created2, accessed1, accessed2, written1, written2;
        public uint sizeHigh, sizeLow, tag, reserved;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string shortName;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr FindFirstFileW(string name, out FindData data);
    [DllImport("kernel32.dll")]
    static extern bool FindClose(IntPtr handle);
    // The tag of the reparse point at this path, 0 for none, -1 when the
    // path cannot be looked at.
    public static long Tag(string path) {
        FindData d;
        IntPtr h = FindFirstFileW(path, out d);
        if (h == new IntPtr(-1)) return -1;
        FindClose(h);
        return (d.attributes & 0x400) != 0 ? (long)d.tag : 0;
    }
}'
        }
        $name = $Info.FullName.TrimEnd('\', '/')
        if ($name.Length -ge 248 -and -not $name.StartsWith('\\')) { $name = '\\?\' + $name }
        $tag = [SandboxReparse]::Tag($name)
    } catch { return $true }
    if ($tag -lt 0) { return $true }
    return (($tag -band 0x20000000) -ne 0)
}

# A directory of the host's as the container would name it, by the path it
# was given under and by the one its links lead to. What a mount is compared
# with has to be resolved as the mount is, or a home directory that is
# reached through a link stops being refused.
function Get-ContainerForms {
    param([string]$Path)
    if (-not $Path) { return }
    $given = ConvertTo-ContainerPath $Path
    $given
    if ($env:SANDBOX_FAKE_PATH_EXISTS) { return }
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $why = $script:HostPathWhy
    $real = Resolve-LinkPath (Resolve-Path -LiteralPath $Path).ProviderPath
    $script:HostPathWhy = $why
    if (-not $real) { return }
    $real = ConvertTo-ContainerPath $real.TrimEnd('\', '/')
    if ($real -and $real -ne $given) { $real }
}

# Whether Path is below Dir, both as a container names them. As text, whatever
# the letters' case, and not with -like: a directory may have [ or ] in its
# name, and -like reads those as a choice of letters: a home directory below
# `a[b]` would not be "below" it, and that directory could be mounted.
function Test-PathBelow {
    param([string]$Path, [string]$Dir)
    return $Path.StartsWith("$Dir/", [StringComparison]::OrdinalIgnoreCase)
}

# The reason a resolved path cannot be mounted in Mode (ro or rw), or '' when it
# can. Comparisons are case-insensitive (-eq, Test-PathBelow), which is right
# for Windows paths.
function Get-HostMountReason {
    param([string]$Mode, [string]$Src)
    $dst = ConvertTo-ContainerPath $Src
    if (Test-ReservedContainerPath $dst) { return "$Src is a system path inside the container" }
    # The home directory by both its names: the mount's source has had its
    # links followed, and the home may be reached through one.
    foreach ($homeC in @(Get-ContainerForms (Get-SandboxHomeDir))) {
        if ($homeC -eq $dst -or (Test-PathBelow $homeC $dst)) {
            if ($Mode -eq 'ro') { return "$Src contains your home directory, and read-only is not confidentiality" }
            return "$Src contains your home directory, which holds what your host runs at login"
        }
        if ($Mode -eq 'rw') {
            # The home's hidden entries, and the two directories by name.
            $runs = $dst.StartsWith("$homeC/.", [StringComparison]::OrdinalIgnoreCase)
            foreach ($dir in @("$homeC/Library", "$homeC/AppData")) {
                if ($dst -eq $dir -or (Test-PathBelow $dst $dir)) { $runs = $true }
            }
            if ($runs) {
                return "$Src is where your host keeps what it runs at login; writable, it escapes the sandbox"
            }
        }
    }
    # The host working directory, not Get-ContainerWorkdir: SANDBOX_WORKDIR
    # moves the project's mount point, not the directory mounted writable. A
    # directory *containing* the project is allowed, and Get-HostMountNote
    # makes sure it is said out loud.
    foreach ($projC in @(Get-ContainerForms (Get-HostWorkdir))) {
        if ($projC -eq $dst) { return "$Src is the project, which is already mounted writable" }
    }
    return ''
}

# What deserves attention about a path that will be mounted, or '' — the mirror
# of host_mount_note. A parent of the project hands the agent every sibling of
# it, and, read-only, leaves a writable hole where the project is.
function Get-HostMountNote {
    param([string]$Mode, [string]$Src)
    $dst = ConvertTo-ContainerPath $Src
    $projC = ConvertTo-ContainerPath (Get-HostWorkdir)
    $inside = $false
    foreach ($form in @(Get-ContainerForms (Get-HostWorkdir))) {
        if (Test-PathBelow $form $dst) { $inside = $true }
    }
    if (-not $inside) { return '' }
    if ($Mode -eq 'rw') { return 'contains the project' }
    # Never the /workspace fallback, whose note would print again: see
    # host_mount_note for why a refused path never gets this far.
    $workdir = Get-ContainerWorkdir
    if ($workdir -eq $projC) { return 'contains the project, which stays writable' }
    return "contains the project, which is writable only at $workdir"
}

# Where in the container a resolved path is mounted: at its own name, as the
# container spells it, but for one case. A path inside the project goes where
# the project is. The project is mounted under the name it was entered by,
# which may be a link or a junction, and the path has had its links followed:
# mounted under its own name, `--sandbox-ro .\sub` from such a project would
# pin a directory the session never looks in, and leave the project's `sub`
# writable. The project's own name is kept, because the agent's memory is
# filed under it.
function Get-HostMountTarget {
    param([string]$Src)
    $dst = ConvertTo-ContainerPath $Src
    $forms = @(Get-ContainerForms (Get-HostWorkdir))
    if ($forms.Count -gt 1 -and (Test-PathBelow $dst $forms[1]) -and -not (Test-PathBelow $dst $forms[0])) {
        $dst = $forms[0] + $dst.Substring($forms[1].Length)
    }
    return $dst
}

function Get-HostMountArgs {
    # Always an array, never $null, and never an empty element (see Get-GitEnvArgs).
    $mountArgs = @()
    # "mode:path" across both modes: a path given twice in one mode is mounted
    # once, and one given in both is refused rather than settled by whichever
    # docker happens to apply last.
    $seen = @()
    $modes = @(
        @{ Mode = 'ro'; Other = 'rw'; Label = 'read-only'; Paths = $script:ReadOnlyPaths },
        @{ Mode = 'rw'; Other = 'ro'; Label = 'read-write'; Paths = $script:ReadWritePaths }
    )
    foreach ($m in $modes) {
        foreach ($given in $m.Paths) {
            $src = Resolve-HostPath $given
            if (-not $src) {
                if ($script:HostPathWhy) { Stop-Launcher "--sandbox-$($m.Mode): $($script:HostPathWhy)" }
                # Refuse rather than let docker create the path on the host as a
                # directory and mount that.
                Stop-Launcher "--sandbox-$($m.Mode): $given does not exist"
            }
            $reason = Get-HostMountReason $m.Mode $src
            if ($reason) { Stop-Launcher "--sandbox-$($m.Mode): $reason" }
            $dst = Get-HostMountTarget $src
            if ($seen -contains "$($m.Mode):$dst") { continue }
            if ($seen -contains "$($m.Other):$dst") {
                Stop-Launcher "--sandbox-$($m.Mode): $src is also given to --sandbox-$($m.Other); pick one"
            }
            $seen += "$($m.Mode):$dst"
            Write-Note "$($m.Label): $src"
            $note = Get-HostMountNote $m.Mode $src
            if ($note) {
                Write-Note "  warning: $src $note;"
                if ($m.Mode -eq 'ro') {
                    Write-Note "  everything else under it, other projects included, is readable by the agent"
                } else {
                    Write-Note "  everything under it, other projects included, is writable by the agent"
                }
            }
            if ($m.Mode -eq 'ro') { $mountArgs += @('-v', "${src}:${dst}:ro") }
            else { $mountArgs += @('-v', "${src}:${dst}") }
        }
    }
    return ,$mountArgs
}

# --- GPU -------------------------------------------------------------------
# The mirror of gpu_args in the shell launcher, which carries the full note: an
# NVIDIA GPU is passed through by default whenever the daemon can supply one,
# which Docker Desktop does on its WSL 2 backend. The host decides only whether
# asking is worth a container start; the daemon gives the answer.

# A sign of an NVIDIA driver on this host. The Windows driver installs
# nvidia-smi.exe into System32; /dev/nvidiactl covers pwsh on Linux.
# SANDBOX_FAKE_NVIDIA_HOST pins the answer for tests.
function Test-NvidiaOnHost {
    if ($env:SANDBOX_FAKE_NVIDIA_HOST -eq 'yes') { return $true }
    if ($env:SANDBOX_FAKE_NVIDIA_HOST -eq 'no') { return $false }
    if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) { return $true }
    return (Test-Path -LiteralPath '/dev/nvidiactl')
}

# Ask the daemon, under the session's own hardening, and list the GPUs that
# reached the container. Returns @{ Names = 'A, B'; Error = "docker's reason" }.
function Invoke-GpuProbe {
    # Each stderr line arrives as an ErrorRecord. Its Exception.Message is the
    # line's text; "$_" is not, because an *empty* line stringifies as
    # "System.Management.Automation.RemoteException", and docker puts one right
    # before its footer, where it would pass for the reason.
    $lines = @(& docker run --rm --gpus all --cap-drop=ALL --security-opt=no-new-privileges `
                   $Image nvidia-smi -L 2>&1 | ForEach-Object {
                       if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
                   })
    $lines = @($lines | ForEach-Object { $_ -split "`r?`n" } |
               Where-Object { $_.Trim() -and $_ -notlike "Run 'docker run --help'*" })
    $names = @()
    foreach ($line in $lines) {
        if ($line -match '^GPU \d+: (.+?)( \(UUID.*)?$') { $names += $Matches[1] }
    }
    $err = ''
    if ($names.Count -eq 0 -and $lines.Count -gt 0) { $err = $lines[-1].Trim() }
    return @{ Names = ($names -join ', '); Error = $err }
}

function Get-GpuArgs {
    # Always an array, never $null (see Get-GitEnvArgs).
    $gpuArgs = @()
    if ($script:SandboxNoGpu) { return ,$gpuArgs }
    if (-not $script:SandboxGpu -and -not (Test-NvidiaOnHost)) { return ,$gpuArgs }
    $probe = Invoke-GpuProbe
    $reason = if ($probe.Error) { $probe.Error } else { 'no GPU was visible inside the container' }
    if ($probe.Names) {
        Write-Note "GPU: $($probe.Names) (--sandbox-no-gpu to leave it out)"
        $gpuArgs = @('--gpus', 'all')
    } elseif ($script:SandboxGpu) {
        Write-Note "--sandbox-gpu: docker could not give this session a GPU:"
        Write-Note "  $reason"
        Stop-Launcher "  is Docker Desktop on its WSL 2 backend, with a current NVIDIA driver in Windows?"
    } else {
        Write-Note "an NVIDIA driver is on this host, but docker could not pass a GPU through:"
        Write-Note "  $reason"
        Write-Note "  Docker Desktop needs its WSL 2 backend for that; or SANDBOX_NO_GPU=1 to stop checking"
    }
    return ,$gpuArgs
}

# --- Apptainer (nested containers) -----------------------------------------
# The mirror of nest_args in the shell launcher, which carries the full note:
# --sandbox-apptainer swaps in a seccomp profile that allows user namespaces
# and mounts inside them (Docker's default with those calls opened, nothing
# else), adds /dev/fuse, drops Docker's masking of /proc so that a nested PID
# namespace can have a /proc of its own, and, where the daemon enforces
# AppArmor, runs under a profile that permits it. Capabilities stay dropped. What the daemon needs is
# asked of the daemon, with a probe container under the session's hardening.

# The profile the setup instructions create. SANDBOX_APPARMOR_PROFILE names
# another, for a host whose administrator loads them under their own names.
$ApparmorProfileDefault = 'sandbox-userns'

# Docker's default profile (moby docker-v29.10.2) with the namespace and mount
# calls allowed without CAP_SYS_ADMIN. Generated by tools/gen-seccomp.sh. A
# double-quoted here-string, because this file is itself embedded in a
# single-quoted one; the profile holds nothing a double-quoted string expands.
$SeccompProfile = @"
{
 "defaultAction": "SCMP_ACT_ERRNO",
 "defaultErrnoRet": 1,
 "archMap": [
  {"architecture": "SCMP_ARCH_X86_64", "subArchitectures": ["SCMP_ARCH_X86", "SCMP_ARCH_X32"]},
  {"architecture": "SCMP_ARCH_AARCH64", "subArchitectures": ["SCMP_ARCH_ARM"]},
  {"architecture": "SCMP_ARCH_MIPS64", "subArchitectures": ["SCMP_ARCH_MIPS", "SCMP_ARCH_MIPS64N32"]},
  {"architecture": "SCMP_ARCH_MIPS64N32", "subArchitectures": ["SCMP_ARCH_MIPS", "SCMP_ARCH_MIPS64"]},
  {"architecture": "SCMP_ARCH_MIPSEL64", "subArchitectures": ["SCMP_ARCH_MIPSEL", "SCMP_ARCH_MIPSEL64N32"]},
  {"architecture": "SCMP_ARCH_MIPSEL64N32", "subArchitectures": ["SCMP_ARCH_MIPSEL", "SCMP_ARCH_MIPSEL64"]},
  {"architecture": "SCMP_ARCH_S390X", "subArchitectures": ["SCMP_ARCH_S390"]},
  {"architecture": "SCMP_ARCH_RISCV64", "subArchitectures": null},
  {"architecture": "SCMP_ARCH_LOONGARCH64", "subArchitectures": null}
 ],
 "syscalls": [
  {"names": [
    "accept", "accept4", "access", "adjtimex", "alarm", "bind", "brk", "cachestat", "capget",
    "capset", "chdir", "chmod", "chown", "chown32", "clock_adjtime", "clock_adjtime64",
    "clock_getres", "clock_getres_time64", "clock_gettime", "clock_gettime64",
    "clock_nanosleep", "clock_nanosleep_time64", "close", "close_range", "connect",
    "copy_file_range", "creat", "dup", "dup2", "dup3", "epoll_create", "epoll_create1",
    "epoll_ctl", "epoll_ctl_old", "epoll_pwait", "epoll_pwait2", "epoll_wait", "epoll_wait_old",
    "eventfd", "eventfd2", "execve", "execveat", "exit", "exit_group", "faccessat",
    "faccessat2", "fadvise64", "fadvise64_64", "fallocate", "fanotify_mark", "fchdir", "fchmod",
    "fchmodat", "fchmodat2", "fchown", "fchown32", "fchownat", "fcntl", "fcntl64", "fdatasync",
    "fgetxattr", "flistxattr", "flock", "fork", "fremovexattr", "fsetxattr", "fstat", "fstat64",
    "fstatat64", "fstatfs", "fstatfs64", "fsync", "ftruncate", "ftruncate64", "futex",
    "futex_requeue", "futex_time64", "futex_wait", "futex_waitv", "futex_wake", "futimesat",
    "getcpu", "getcwd", "getdents", "getdents64", "getegid", "getegid32", "geteuid",
    "geteuid32", "getgid", "getgid32", "getgroups", "getgroups32", "getitimer", "getpeername",
    "getpgid", "getpgrp", "getpid", "getppid", "getpriority", "getrandom", "getresgid",
    "getresgid32", "getresuid", "getresuid32", "getrlimit", "get_robust_list", "getrusage",
    "getsid", "getsockname", "getsockopt", "get_thread_area", "gettid", "gettimeofday",
    "getuid", "getuid32", "getxattr", "getxattrat", "inotify_add_watch", "inotify_init",
    "inotify_init1", "inotify_rm_watch", "io_cancel", "ioctl", "io_destroy", "io_getevents",
    "io_pgetevents", "io_pgetevents_time64", "ioprio_get", "ioprio_set", "io_setup",
    "io_submit", "ipc", "kill", "landlock_add_rule", "landlock_create_ruleset",
    "landlock_restrict_self", "lchown", "lchown32", "lgetxattr", "link", "linkat", "listen",
    "listmount", "listxattr", "listxattrat", "llistxattr", "_llseek", "lremovexattr", "lseek",
    "lsetxattr", "lstat", "lstat64", "madvise", "map_shadow_stack", "membarrier",
    "memfd_create", "memfd_secret", "mincore", "mkdir", "mkdirat", "mknod", "mknodat", "mlock",
    "mlock2", "mlockall", "mmap", "mmap2", "mprotect", "mq_getsetattr", "mq_notify", "mq_open",
    "mq_timedreceive", "mq_timedreceive_time64", "mq_timedsend", "mq_timedsend_time64",
    "mq_unlink", "mremap", "mseal", "msgctl", "msgget", "msgrcv", "msgsnd", "msync", "munlock",
    "munlockall", "munmap", "name_to_handle_at", "nanosleep", "newfstatat", "_newselect",
    "open", "openat", "openat2", "pause", "pidfd_open", "pidfd_send_signal", "pipe", "pipe2",
    "pkey_alloc", "pkey_free", "pkey_mprotect", "poll", "ppoll", "ppoll_time64", "prctl",
    "pread64", "preadv", "preadv2", "prlimit64", "process_mrelease", "pselect6",
    "pselect6_time64", "pwrite64", "pwritev", "pwritev2", "read", "readahead", "readlink",
    "readlinkat", "readv", "recv", "recvfrom", "recvmmsg", "recvmmsg_time64", "recvmsg",
    "remap_file_pages", "removexattr", "removexattrat", "rename", "renameat", "renameat2",
    "restart_syscall", "riscv_hwprobe", "rmdir", "rseq", "rt_sigaction", "rt_sigpending",
    "rt_sigprocmask", "rt_sigqueueinfo", "rt_sigreturn", "rt_sigsuspend", "rt_sigtimedwait",
    "rt_sigtimedwait_time64", "rt_tgsigqueueinfo", "sched_getaffinity", "sched_getattr",
    "sched_getparam", "sched_get_priority_max", "sched_get_priority_min", "sched_getscheduler",
    "sched_rr_get_interval", "sched_rr_get_interval_time64", "sched_setaffinity",
    "sched_setattr", "sched_setparam", "sched_setscheduler", "sched_yield", "seccomp", "select",
    "semctl", "semget", "semop", "semtimedop", "semtimedop_time64", "send", "sendfile",
    "sendfile64", "sendmmsg", "sendmsg", "sendto", "setfsgid", "setfsgid32", "setfsuid",
    "setfsuid32", "setgid", "setgid32", "setgroups", "setgroups32", "setitimer", "setpgid",
    "setpriority", "setregid", "setregid32", "setresgid", "setresgid32", "setresuid",
    "setresuid32", "setreuid", "setreuid32", "setrlimit", "set_robust_list", "setsid",
    "setsockopt", "set_thread_area", "set_tid_address", "setuid", "setuid32", "setxattr",
    "setxattrat", "shmat", "shmctl", "shmdt", "shmget", "shutdown", "sigaltstack", "signalfd",
    "signalfd4", "sigprocmask", "sigreturn", "socketcall", "socketpair", "splice", "stat",
    "stat64", "statfs", "statfs64", "statmount", "statx", "symlink", "symlinkat", "sync",
    "sync_file_range", "syncfs", "sysinfo", "tee", "tgkill", "time", "timer_create",
    "timer_delete", "timer_getoverrun", "timer_gettime", "timer_gettime64", "timer_settime",
    "timer_settime64", "timerfd_create", "timerfd_gettime", "timerfd_gettime64",
    "timerfd_settime", "timerfd_settime64", "times", "tkill", "truncate", "truncate64",
    "ugetrlimit", "umask", "uname", "unlink", "unlinkat", "uretprobe", "utime", "utimensat",
    "utimensat_time64", "utimes", "vfork", "vmsplice", "wait4", "waitid", "waitpid", "write",
    "writev"
   ],
   "action": "SCMP_ACT_ALLOW"},
  {"names": [
    "process_vm_readv", "process_vm_writev", "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"minKernel": "4.8"}},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 3, "op": "SCMP_CMP_LT"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 7, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 9, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 10, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 13, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 14, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 15, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 16, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 17, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 18, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 21, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 22, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 24, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 26, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 27, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 28, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 29, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 30, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 31, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 32, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 33, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 35, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 36, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 39, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 41, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 42, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 43, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 44, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "socket"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 45, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 0, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 8, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131072, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 131080, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "personality"
   ],
   "action": "SCMP_ACT_ALLOW",
   "args": [{"index": 0, "value": 4294967295, "op": "SCMP_CMP_EQ"}]},
  {"names": [
    "sync_file_range2", "swapcontext"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["ppc64le"]}},
  {"names": [
    "arm_fadvise64_64", "arm_sync_file_range", "sync_file_range2", "breakpoint", "cacheflush",
    "set_tls"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["arm", "arm64"]}},
  {"names": [
    "arch_prctl"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["amd64", "x32"]}},
  {"names": [
    "modify_ldt"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["amd64", "x32", "x86"]}},
  {"names": [
    "s390_pci_mmio_read", "s390_pci_mmio_write", "s390_runtime_instr"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["s390", "s390x"]}},
  {"names": [
    "riscv_flush_icache"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"arches": ["riscv64"]}},
  {"names": [
    "open_by_handle_at"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_DAC_READ_SEARCH"]}},
  {"names": [
    "bpf", "clone", "clone3", "fanotify_init", "fsconfig", "fsmount", "fsopen", "fspick",
    "lookup_dcookie", "lsm_get_self_attr", "lsm_list_modules", "lsm_set_self_attr", "mount",
    "mount_setattr", "move_mount", "open_tree", "perf_event_open", "quotactl", "quotactl_fd",
    "setdomainname", "sethostname", "setns", "syslog", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_ADMIN"]}},
  {"names": [
    "reboot"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_BOOT"]}},
  {"names": [
    "chroot"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_CHROOT"]}},
  {"names": [
    "delete_module", "init_module", "finit_module"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_MODULE"]}},
  {"names": [
    "acct"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_PACCT"]}},
  {"names": [
    "kcmp", "pidfd_getfd", "process_madvise", "process_vm_readv", "process_vm_writev", "ptrace"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_PTRACE"]}},
  {"names": [
    "iopl", "ioperm"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_RAWIO"]}},
  {"names": [
    "settimeofday", "stime", "clock_settime", "clock_settime64"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_TIME"]}},
  {"names": [
    "vhangup"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_TTY_CONFIG"]}},
  {"names": [
    "get_mempolicy", "mbind", "set_mempolicy", "set_mempolicy_home_node"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYS_NICE"]}},
  {"names": [
    "syslog"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_SYSLOG"]}},
  {"names": [
    "bpf"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_BPF"]}},
  {"names": [
    "perf_event_open"
   ],
   "action": "SCMP_ACT_ALLOW",
   "includes": {"caps": ["CAP_PERFMON"]}},
  {"names": [
    "chroot", "clone", "clone3", "fsconfig", "fsmount", "fsopen", "fspick", "mount",
    "mount_setattr", "move_mount", "open_tree", "pivot_root", "setdomainname", "sethostname",
    "setns", "umount", "umount2", "unshare"
   ],
   "action": "SCMP_ACT_ALLOW"}
 ]
}
"@

# The docker CLI reads the file and sends its contents, so it lives on this
# machine. Rewritten every time: it is a cache. Returns the path, or ''.
function Write-SeccompProfile {
    $dir = Get-StateDirPath
    $file = Join-Path $dir "seccomp-nested-$SandboxVersion.json"
    try {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $tmp = "$file.tmp$([System.IO.Path]::GetRandomFileName())"
        $text = ($SeccompProfile -replace "`r`n", "`n") + "`n"
        [System.IO.File]::WriteAllBytes($tmp, [System.Text.UTF8Encoding]::new($false).GetBytes($text))
        Move-Item -LiteralPath $tmp -Destination $file -Force
        return $file
    } catch { return '' }
}

function Test-ImageHasApptainer {
    $v = (& docker image inspect -f '{{index .Config.Labels "sandbox.apptainer"}}' $Image 2>$null | Out-String).Trim()
    return ($LASTEXITCODE -eq 0 -and [bool]$v)
}

# Start a container with the given options plus the session's hardening, and
# do in it what Apptainer does: a user namespace mapped to root, with a mount
# namespace and a PID namespace with its own /proc inside it. Returns @{ Ok = $bool; Error = "the last line" }.
# See Invoke-GpuProbe for why stderr lines are read through Exception.Message.
function Invoke-NestProbe {
    param([string[]]$Options)
    $lines = @(& docker run --rm @Options --cap-drop=ALL --security-opt=no-new-privileges `
                   $Image unshare -Urpfm --mount-proc true 2>&1 | ForEach-Object {
                       if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
                   })
    $ok = ($LASTEXITCODE -eq 0)
    $lines = @($lines | ForEach-Object { $_ -split "`r?`n" } |
               Where-Object { $_.Trim() -and $_ -notlike "Run 'docker run --help'*" })
    $err = ''
    if (-not $ok -and $lines.Count -gt 0) { $err = $lines[-1].Trim() }
    return @{ Ok = $ok; Error = $err }
}

# Works out the options a session needs. Returns @{ Ok; Args; Error; Why;
# AppArmor }, where Why is fuse | apparmor | apparmor-custom | other. Shared by
# the launch (which refuses) and by doctor (which reports).
function Resolve-NestArgs {
    $r = @{ Ok = $false; Args = @(); Error = ''; Why = 'other'; AppArmor = '' }
    $file = Write-SeccompProfile
    if (-not $file) {
        $r.Error = "could not write the seccomp profile under $(Get-StateDirPath)"
        return $r
    }
    $base = @("--security-opt=seccomp=$file", '--security-opt=systempaths=unconfined', '--device=/dev/fuse')

    $secopts = (& docker info --format '{{.SecurityOptions}}' 2>$null | Out-String)
    if ($secopts -notmatch 'name=apparmor') {
        $p = Invoke-NestProbe $base
        if ($p.Ok) { $r.Ok = $true; $r.Args = $base; return $r }
        $r.Error = $p.Error
        if ($p.Error -like '*/dev/fuse*') { $r.Why = 'fuse' }
        return $r
    }

    $custom = [bool]$env:SANDBOX_APPARMOR_PROFILE
    $profileName = if ($custom) { $env:SANDBOX_APPARMOR_PROFILE } else { $ApparmorProfileDefault }
    $p = Invoke-NestProbe ($base + @("--security-opt=apparmor=$profileName"))
    if ($p.Ok) {
        $r.Ok = $true; $r.AppArmor = $profileName
        $r.Args = $base + @("--security-opt=apparmor=$profileName")
        return $r
    }
    $r.Error = $p.Error
    if ($p.Error -like '*/dev/fuse*') { $r.Why = 'fuse'; return $r }
    # A profile asked for by name is the answer or it is not.
    if ($custom) { $r.Why = 'apparmor-custom'; return $r }
    # Without Ubuntu's restriction no profile is needed, only to step out of
    # docker-default.
    $p = Invoke-NestProbe ($base + @('--security-opt=apparmor=unconfined'))
    if ($p.Ok) {
        $r.Ok = $true; $r.AppArmor = 'unconfined'; $r.Error = ''
        $r.Args = $base + @('--security-opt=apparmor=unconfined')
        return $r
    }
    $r.Error = $p.Error
    $r.Why = if ($p.Error -like '*/dev/fuse*') { 'fuse' } else { 'apparmor' }
    return $r
}

function Get-NestArgs {
    # Always an array, never $null (see Get-GitEnvArgs).
    $nestArgs = @()
    if (-not $script:SandboxApptainer) { return ,$nestArgs }
    $r = Resolve-NestArgs
    if (-not $r.Ok) {
        $reason = if ($r.Error) { $r.Error } else { 'the probe container failed without saying why' }
        Write-Note "--sandbox-apptainer: docker could not start a session that can run Apptainer:"
        Write-Note "  $reason"
        switch ($r.Why) {
            'fuse' {
                Write-Note "  The docker daemon's host has no /dev/fuse, which Apptainer needs to mount"
                Write-Note "  an image. Is Docker Desktop on its WSL 2 backend?"
            }
            'apparmor-custom' {
                Write-Note "  SANDBOX_APPARMOR_PROFILE names `"$($env:SANDBOX_APPARMOR_PROFILE)`". Is it loaded on the docker"
                Write-Note "  daemon's host (sudo aa-status), and does it allow user namespaces?"
            }
            'apparmor' {
                Write-Note "  AppArmor on the docker daemon's host does not let a container create user"
                Write-Note "  namespaces (Ubuntu 23.10 and later). Allow it for the sandbox by loading"
                Write-Note "  this profile there, once, as root. It survives reboots:"
                foreach ($line in @(
                    '',
                    "sudo tee /etc/apparmor.d/$ApparmorProfileDefault >/dev/null <<'EOF'",
                    'abi <abi/4.0>,',
                    'include <tunables/global>',
                    '',
                    "profile $ApparmorProfileDefault flags=(unconfined) {",
                    '  userns,',
                    '}',
                    'EOF',
                    "sudo apparmor_parser -r /etc/apparmor.d/$ApparmorProfileDefault",
                    '')) { [Console]::Error.WriteLine($line) }
                Write-Note "  Then start the session again."
            }
            default {
                Write-Note "  User namespaces may be switched off on the docker daemon's host."
            }
        }
        exit 1
    }
    if (-not (Test-ImageHasApptainer)) {
        Write-Note "--sandbox-apptainer: this image has no Apptainer in it. Add it with:"
        Write-Note "  & ([scriptblock]::Create((irm $RawBase/install/$Agent.ps1))) -WithApptainer"
    }
    Write-Note "--sandbox-apptainer: this session can create user namespaces and mount"
    Write-Note "  inside them, so Apptainer runs. The container is still the boundary,"
    Write-Note "  but more of the host's kernel is reachable from inside it."
    $nestArgs = @($r.Args)
    return ,$nestArgs
}

# What docker is told about the session's terminal and its input: the mirror of
# docker_tty_args. SANDBOX_FAKE_TERMINALS names the descriptors that are one, for
# the tests, which have none.
function Get-TtyArgs {
    if (Test-Path Env:SANDBOX_FAKE_TERMINALS) {
        $fake = @("$env:SANDBOX_FAKE_TERMINALS" -split ' ')
        $in = $fake -contains '0'; $out = $fake -contains '1'
    } else {
        $in = -not [Console]::IsInputRedirected; $out = -not [Console]::IsOutputRedirected
    }
    if (-not $in) { return '-i' }
    if ($out) { return '-it' }
}

function Invoke-Container {
    param([string[]]$Passthrough)
    $profilePart = if ($script:SandboxProfile) { "-$($script:SandboxProfile)" } else { '' }
    $name = "$Agent-$(Get-VolumeUser)-$(Get-ProjectSlug)$profilePart-$([DateTimeOffset]::Now.ToUnixTimeSeconds())"
    $workdir = Get-ContainerWorkdir
    # --init puts docker-init (tini) at PID 1, so processes orphaned inside the
    # container are reaped. With the agent at PID 1 they stay zombies, since
    # neither Claude Code nor node reaps children it did not spawn.
    # The finally is for the credential, on every way out of here: a refusal
    # after it was found (the GPU, nesting) as well as docker's own return.
    try {
        $dockerArgs = @('run') + @(Get-TtyArgs) + @(
            '--rm', '--init',
            '--name', $name,
            '-v', "$(Get-HostWorkdir):$workdir",
            '-w', $workdir
        ) + $MountArgs + @($script:HostMountArgs) + @(Get-GitEnvArgs) + @(Get-GpuArgs) + @(Get-NestArgs) + @(
            '--cap-drop=ALL',
            '--security-opt=no-new-privileges',
            $Image, $AgentBin
        ) + $Passthrough
        & docker @dockerArgs
        exit $LASTEXITCODE
    } finally {
        Clear-GitSecrets
    }
}

# Overridden by codex-sandbox.ps1, which has no self-updater to lean on.
function Invoke-PreRun { }

# --- listing and deleting logins ---------------------------------------------
# Who a config volume is logged in as, in the agent's own words: it is asked,
# in a container with that volume mounted, and what it prints is passed on.
# Each launcher supplies the command by overriding Get-ProfileLoginStatus.
function Get-ProfileLoginStatus { param([string]$Volume) return @() }

function Show-OneProfile {
    param([string]$Name, [string]$Volume)
    Write-Host ("  {0,-14} {1}" -f $Name, $Volume)
    & docker volume inspect $Volume 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "                 no volume yet: never used"
        return
    }
    # What answers is the login's own copy of the agent, which a session can
    # have changed: its words are shown, and nothing a terminal would act on.
    $lines = @(Get-ProfileLoginStatus $Volume | ForEach-Object { ("$_" -replace '\p{Cc}', '').TrimEnd() } | Where-Object { $_ })
    if ($lines.Count -eq 0) { $lines = @('could not be determined') }
    elseif ($lines[0] -clike 'Not logged in*') { $lines = @('not logged in') }
    foreach ($l in $lines) { Write-Host "                 $l" }
}

function Show-Profiles {
    Assert-Image
    Write-Host "$AgentName logins for $(Get-SandboxUser)"
    Show-OneProfile 'default' "$Agent-config-$(Get-VolumeUser)"
    foreach ($name in (Get-ProfileNames)) {
        Show-OneProfile $name "$Agent-profile-$name-$(Get-VolumeUser)"
    }
    Write-Host ''
    Write-Host 'Use one with --sandbox-profile NAME; remove one with --sandbox-delete-profile NAME.'
}

# Deleting a profile deletes a login, and whatever settings were made under
# it, for good. So it asks, and with no terminal to ask on it wants --yes
# rather than guessing either way.
function Remove-Profile {
    param([string]$Name, [string]$Yes)
    if (-not $Name) { Stop-Launcher "--sandbox-delete-profile needs a name" }
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Stop-Launcher "docker is not installed or not on PATH — see $RepoUrl"
    }
    if ($Name -ceq 'default') {
        Write-Note "the default login is not a profile, and is not deleted this way"
        if ($script:SharedDirs) { Write-Note "  (its volume also holds what every login shares: $($script:SharedDirs -join ' '))" }
        Stop-Launcher "  to remove the sandbox and every login: the installer's -Uninstall -Purge"
    }
    if (-not (Test-ProfileName $Name)) { Stop-Launcher "`"$Name`" is not a profile name" }
    $vol = "$Agent-profile-$Name-$(Get-VolumeUser)"
    & docker volume inspect $vol 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Note "there is no profile called $Name"
        Stop-Launcher "  $LauncherName --sandbox-list-profiles shows the ones there are"
    }
    if ($Yes -cne '--yes') {
        Write-Note "this deletes the $AgentName login `"$Name`": its account, and the settings and"
        Write-Note "  plugins set up under it (volume $vol)."
        if ($script:SharedDirs) { Write-Note "  Project memory and session history are shared by every login, and are kept." }
        if ([Console]::IsInputRedirected) { Stop-Launcher "  not deleting without being asked to: add --yes" }
        $reply = Read-Host 'sandbox: delete it? [y/N]'
        if ($reply -notmatch '^(y|yes)$') { Write-Note 'kept'; exit 1 }
    }
    $out = (& docker volume rm $vol 2>&1 |
        ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } |
        Out-String).Trim()
    if ($LASTEXITCODE -eq 0) { Write-Note "deleted profile $Name"; exit 0 }
    if ($out) { [Console]::Error.WriteLine($out) }
    Stop-Launcher "could not delete $vol — is a session still running under that profile?"
}

function Show-Doctor {
    Write-Host "$AgentName sandbox — doctor"
    Write-Host "  launcher version    $SandboxVersion"
    Write-Host "  user                $(Get-SandboxUser)"
    Write-Host "  login profile       $(if ($script:SandboxProfile) { $script:SandboxProfile } else { 'default' })"
    $refusal = Get-WorkdirRefusal
    if (-not $refusal) { $refusal = Get-HomeRefusal }
    if ($refusal) {
        Write-Host "  project mount       REFUSED — $refusal"
    } else {
        Write-Host "  project mount       $(Get-HostWorkdir) -> $(Get-ContainerWorkdir)"
    }
    # A setting that belongs to the Apptainer runtime stops a launch. Here it
    # is reported, and the report goes on.
    $refused = @(Get-RuntimeRefusal)
    if ($refused.Count -gt 0) { Write-Host "  settings            REFUSED — $($refused[0])" }
    # What --sandbox-ro or --sandbox-rw would mount, or why it would refuse.
    # Reported, never fatal.
    foreach ($m in @(@{ Mode = 'ro'; Label = 'read-only mount '; Paths = $script:ReadOnlyPaths },
                     @{ Mode = 'rw'; Label = 'read-write mount'; Paths = $script:ReadWritePaths })) {
        foreach ($given in $m.Paths) {
            $src = Resolve-HostPath $given
            if (-not $src -and $script:HostPathWhy) { Write-Host "  $($m.Label)    $given REFUSED — $($script:HostPathWhy)"; continue }
            if (-not $src) { Write-Host "  $($m.Label)    $given REFUSED — does not exist"; continue }
            $reason = Get-HostMountReason $m.Mode $src
            if ($reason) { Write-Host "  $($m.Label)    $given REFUSED — $reason"; continue }
            $note = Get-HostMountNote $m.Mode $src
            if ($note) { Write-Host "  $($m.Label)    $src -> $(Get-HostMountTarget $src) ($note)" }
            else { Write-Host "  $($m.Label)    $src -> $(Get-HostMountTarget $src)" }
        }
    }

    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Write-Host "  docker              NOT INSTALLED"; return
    }
    & docker info 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "  docker              UNREACHABLE"; return }
    Write-Host "  docker              ok"

    & docker image inspect $Image 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $built = (& docker image inspect -f '{{index .Config.Labels "sandbox.installer_version"}}' $Image 2>&1 | Out-String).Trim()
        Write-Host "  image               $Image"
        Write-Host "  image built by      installer v$built"
        $base = (& docker image inspect -f '{{index .Config.Labels "sandbox.base_fetched"}}' $Image 2>$null | Out-String).Trim()
        Write-Host "  image system        $(Get-AgeText (Get-DaysSince $base))"
    } else {
        Write-Host "  image               MISSING ($Image)"
    }

    # Whether a session would get a GPU, probed whatever the host gate says.
    & docker image inspect $Image 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $probe = Invoke-GpuProbe
        if ($probe.Names) {
            if ($script:SandboxNoGpu) { Write-Host "  gpu                 $($probe.Names) — left out, SANDBOX_NO_GPU is set" }
            elseif ($script:SandboxGpu -or (Test-NvidiaOnHost)) { Write-Host "  gpu                 $($probe.Names) — passed through" }
            else {
                Write-Host "  gpu                 $($probe.Names) — the daemon has it but this host shows no"
                Write-Host "                      NVIDIA driver, so pass it with --sandbox-gpu"
            }
        } elseif (Test-NvidiaOnHost) {
            Write-Host "  gpu                 an NVIDIA driver is on this host, but docker cannot pass it"
            Write-Host "                      through ($($probe.Error)) — is Docker Desktop on its WSL 2 backend?"
        } else {
            Write-Host "  gpu                 none"
        }
    }

    # Whether --sandbox-apptainer would work, and whether there is an Apptainer
    # for it to run. Probed whether or not the flag was given.
    & docker image inspect $Image 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        if (Test-ImageHasApptainer) { Write-Host "  apptainer in image  yes" }
        else { Write-Host "  apptainer in image  no — re-run the installer with -WithApptainer to add it" }
        $nest = Resolve-NestArgs
        if ($nest.Ok) {
            if (-not $nest.AppArmor) { Write-Host "  nested containers   ok — run Apptainer with --sandbox-apptainer" }
            elseif ($nest.AppArmor -eq 'unconfined') { Write-Host "  nested containers   ok (AppArmor: unconfined) — run Apptainer with --sandbox-apptainer" }
            else { Write-Host "  nested containers   ok (AppArmor profile $($nest.AppArmor)) — run Apptainer with --sandbox-apptainer" }
        } else {
            $reason = if ($nest.Error) { $nest.Error } else { 'the probe failed without saying why' }
            Write-Host "  nested containers   UNAVAILABLE ($reason)"
            switch ($nest.Why) {
                'fuse'            { Write-Host "                      the docker host has no /dev/fuse" }
                'apparmor'        { Write-Host "                      AppArmor needs a profile loaded once, as root; a launch"
                                    Write-Host "                      with --sandbox-apptainer prints the commands" }
                'apparmor-custom' { Write-Host "                      is the profile in SANDBOX_APPARMOR_PROFILE loaded? (sudo aa-status)" }
                default           { Write-Host "                      are user namespaces switched off on the docker host?" }
            }
        }
    }

    foreach ($v in $Volumes) {
        & docker volume inspect $v 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Host "  volume $v ok" }
        elseif ($script:SandboxProfile -and $v -eq $ConfigVol) {
            Write-Host "  volume $v not created yet — the first launch under this profile does it"
        }
        else { Write-Host "  volume $v MISSING" }
    }

    # What every login of this agent has in common, and where it is kept.
    # Reported for the default login too: it is the one whose volume holds it.
    if ($script:SharedDirs) {
        if (Test-DockerSubpath) {
            Write-Host "  shared by logins    $($script:SharedDirs -join ' ')"
            Write-Host "                      kept in $($script:StoreVol), whichever login is used"
        } else {
            $api = Get-DockerApiVersion
            if (-not $api) { $api = 'unknown' }
            Write-Host "  shared by logins    not possible here: it needs Docker Engine 26 (API $($script:DockerSubpathApi)),"
            Write-Host "                      and this docker speaks API $api. --sandbox-profile will"
            Write-Host "                      refuse to start; the default login is unaffected"
        }
    }

    # Every other login this user has for this agent, so that a profile made
    # by a typo, or one no longer wanted, can be seen and removed.
    $active = if ($script:SandboxProfile) { $script:SandboxProfile } else { 'default' }
    $others = @((Get-ProfileNames) | Where-Object { $_ -cne $active })
    if ($others.Count -gt 0) {
        Write-Host "  other profiles      $($others -join ' ') (--sandbox-profile NAME)"
        Write-Host "                      --sandbox-list-profiles shows who each is logged in as;"
        Write-Host "                      --sandbox-delete-profile NAME removes one"
    }

    # State recorded before the mount mirrored the host path is pooled under one
    # directory named for the old fixed mount. Nothing can attribute any of it
    # back to a project, so it is reported, never migrated.
    if ($Agent -eq 'claude') {
        & docker image inspect $Image 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            & docker run --rm --user 0:0 -v "${ConfigVol}:/v" $Image sh -c 'test -d /v/projects/-workspace' 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) {
                Write-Host "  legacy state        projects/-workspace holds sessions and memory recorded"
                Write-Host "                      before the mount mirrored the host path, pooled across"
                Write-Host "                      every project. Nothing is lost; list it with:"
                Write-Host "                        docker run --rm -v ${ConfigVol}:/v $Image ls /v/projects"
            }
        }
    }

    $manifest = Join-Path (Get-StateDirPath) "$Agent.manifest"
    if (Test-Path -LiteralPath $manifest) { Write-Host "  manifest            $manifest" }
    else { Write-Host "  manifest            missing (installed by hand?)" }

    # Availability only — the credential itself is never printed.
    # With SANDBOX_NO_GIT set a launch passes neither identity nor credential,
    # and doctor says so in place of listing them.
    if ($env:SANDBOX_NO_GIT) {
        Write-Host "  git                 switched off for this launch (SANDBOX_NO_GIT): no identity and no credential is passed"
    } elseif (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host "  git                 NOT INSTALLED on this host"
    } else {
        $n = Get-GitConfigValue 'user.name'
        $e = Get-GitConfigValue 'user.email'
        if ($n -or $e) {
            # Printed without its control characters: both are the project's
            # to set, and a terminal obeys what it is sent.
            $nn = if ($n) { $n -replace '\p{Cc}', '' } else { '?' }
            $ee = if ($e) { $e -replace '\p{Cc}', '' } else { '?' }
            Write-Host "  git identity        $nn <$ee>"
        } else {
            Write-Host "  git identity        NONE configured — commits will fail"
        }
        $gitHosts = Get-GitOriginHosts
        if ($gitHosts.Count -eq 0) {
            if ($script:GitHostsBelow) {
                Write-Host "  git credential      no https remote here or in a repository directly below"
            } else {
                Write-Host "  git credential      no https remote here"
            }
        }
        $below = if ($script:GitHostsBelow) { ' (a repository below this directory)' } else { '' }
        foreach ($gitHost in $gitHosts) {
            $found = (Get-GitCredential $gitHost).Count -eq 2
            if ($found) {
                Write-Host "  git credential      available for $gitHost$below — forward with --sandbox-git"
            } elseif ($script:GitTooOld) {
                Write-Host "  git credential      not asked for $gitHost${below}: this git ($($script:GitTooOld)) cannot say which"
                Write-Host "                      credential settings are the repository's own, and here they"
                Write-Host "                      differ from yours. git 2.26 or later can"
            } else {
                Write-Host "  git credential      none stored for $gitHost$below"
            }
            $passed = @()
            if ($script:GitHelpersAsked) { $passed = @(Get-GitRepoPassedOver $gitHost) }
            if ($passed.Count -gt 0) {
                $it = if ($passed.Count -gt 1) { 'them' } else { 'it' }
                Write-Host "                      the $(Get-GitPassedOverText $passed) not used:"
                Write-Host "                      a session can change $it. Set $it in your global git config"
            }
            if ($found -and $gitHost -eq 'github.com') {
                Write-Host "  gh                  logged in to github.com by the same flag"
            }
        }
    }

    try {
        if ($env:SANDBOX_FAKE_UPSTREAM -eq 'fail') { return }
        $latest = if ($env:SANDBOX_FAKE_UPSTREAM) { $env:SANDBOX_FAKE_UPSTREAM }
                  else { ("$(Invoke-RestMethod -Uri "$RawBase/VERSION" -TimeoutSec 3 -ErrorAction Stop)".Trim() -split "`n")[0].Trim() }
        if ($latest -and (Compare-SandboxVersion $latest $SandboxVersion) -gt 0) {
            Write-Host "  upstream            v$latest available — $LauncherName --sandbox-upgrade"
        } elseif ($latest) {
            Write-Host "  upstream            up to date"
        }
    } catch { }
}

# The installer's options arrive as words, and words handed to a script block
# one after another are taken by position: -Check would become the value of
# the first parameter that takes one. So they are sorted into names and values
# first, and which names take a value is read off the installer itself: a
# switch stands alone, and any other option takes the next word, whatever it
# begins with, or what follows a colon. A name the installer has not got is
# refused here: handed over, it would be taken for a loose word and ignored.
# SANDBOX_FAKE_INSTALLER is a test seam: a file to run in place of the
# download.
function Invoke-Upgrade {
    param([string[]]$Passthrough)
    Write-Note "fetching the latest installer from $RawBase"
    $script = if ($env:SANDBOX_FAKE_INSTALLER) { Get-Content -Raw -LiteralPath $env:SANDBOX_FAKE_INSTALLER }
              else { Invoke-RestMethod -Uri "$RawBase/install/$Agent.ps1" }
    $block = [scriptblock]::Create($script)
    $takesValue = @{}
    foreach ($p in $block.Ast.ParamBlock.Parameters) { $takesValue[$p.Name.VariablePath.UserPath] = ($p.StaticType -ne [switch]) }
    $named = @{}
    for ($i = 0; $i -lt $Passthrough.Count; $i++) {
        $m = [regex]::Match($Passthrough[$i], '^-([A-Za-z]\w*)(?::(.*))?$', 'Singleline')
        if (-not $m.Success) { Stop-Launcher "--sandbox-upgrade: `"$($Passthrough[$i])`" is not an option of the installer" }
        # As PowerShell reads a name: any case, and any beginning that fits one option only.
        $name = $m.Groups[1].Value
        $fits = @($takesValue.Keys | Where-Object { $_ -eq $name })
        if ($fits.Count -eq 0) { $fits = @($takesValue.Keys | Where-Object { $_ -like "$name*" }) }
        if ($fits.Count -ne 1) { Stop-Launcher "--sandbox-upgrade: -$name is not an option of the installer" }
        $name = $fits[0]
        # -Name:Value is one word where the words are as typed, and two in a
        # PowerShell window, which hands over "-Name:" and then the value.
        $value = $null
        if ($m.Groups[2].Success -and $m.Groups[2].Value -ne '') { $value = $m.Groups[2].Value }
        elseif ($m.Groups[2].Success -and $i + 1 -lt $Passthrough.Count) { $value = $Passthrough[++$i] }
        elseif ($m.Groups[2].Success) { Stop-Launcher "--sandbox-upgrade: -$name needs a value" }
        if ($null -ne $value) {
            if ($takesValue[$name]) { $named[$name] = $value }
            elseif ($value -match '^\$?true$') { $named[$name] = $true }
            elseif ($value -match '^\$?false$') { }
            else { Stop-Launcher "--sandbox-upgrade: -$name is on or off, and `"$value`" is neither" }
        }
        elseif (-not $takesValue[$name]) { $named[$name] = $true }
        elseif ($i + 1 -lt $Passthrough.Count) { $named[$name] = $Passthrough[++$i] }
        else { Stop-Launcher "--sandbox-upgrade: -$name needs a value" }
    }
    & $block @named
    exit $LASTEXITCODE
}

function Show-LauncherUsage {
    Write-Host @"
$LauncherName — run $AgentName sandboxed in the current directory (v$SandboxVersion)

  $LauncherName [agent arguments...]

Everything is passed through to $AgentBin untouched, except these flags,
which are only recognised in first position:

  --sandbox-git [args...]            also forward a git credential (see below)
  --sandbox-gpu [args...]            require an NVIDIA GPU; refuse to start without one
  --sandbox-no-gpu [args...]         leave the GPU out, even when there is one
  --sandbox-apptainer [args...]      let Apptainer run inside the session (see below)
  --sandbox-ro PATH [args...]        also mount PATH read-only, repeatable (see below)
  --sandbox-rw PATH [args...]        also mount PATH read-write, repeatable (see below)
  --sandbox-profile NAME [args...]   use the login called NAME, not the default (see below)
  --sandbox-runtime docker [args...] the container runtime; on Windows there is one (see below)
  --sandbox-list-profiles            list the logins, and who each is logged in as
  --sandbox-delete-profile NAME      delete a profile and the login in it (asks; --yes to skip)
  --sandbox-doctor                   report on image, volumes and versions
  --sandbox-upgrade [installer opts] re-run the installer to update
  --sandbox-version                  print the sandbox version
  --sandbox-help                     this message

Your git name and email are always passed through, so the agent can commit.
--sandbox-git additionally forwards a credential for the origin remote's host,
so it can push. That credential is scoped to that one host, but within it the
token's own permissions apply — prefer a fine-grained one. Started in a
directory that is not a repository, it looks at the repositories directly
below instead, and forwards one credential for each host they push to.
For github.com the same token also logs in gh, the GitHub CLI in the image, so
the agent can open pull requests, read issues and CI logs, and do anything
else on GitHub that the token allows.

An NVIDIA GPU is passed through automatically when Windows has the NVIDIA
driver and Docker Desktop (on its WSL 2 backend) can hand the GPU over; the
launch names it. The agent gets the driver and nvidia-smi, not a CUDA toolkit:
PyTorch and the like bring their own. It keeps the sandbox's boundary, but
widens the kernel surface the agent reaches and lets it use GPU time and
memory. --sandbox-no-gpu leaves it out. --sandbox-gpu asks Docker even when
no driver shows here, and refuses to start without a GPU.

--sandbox-apptainer lets the agent run Apptainer containers inside the
session. It allows what unprivileged Apptainer needs and a stock container is
denied: creating user namespaces, mounting inside them, /dev/fuse, and a
/proc that Docker has not partly hidden. The sandbox stays the boundary, with
the same dropped capabilities, but more of the kernel is reachable from
inside it, so it is opt-in. Apptainer itself is
in the image only if the installer was run with -WithApptainer.

--sandbox-ro PATH (or --sandbox-ro=PATH) mounts a host directory or file into
the session read-only, at the same path it has on the host (C:\data becomes
/mnt/c/data, like the project). Repeat it for more. Relative paths resolve
against the current directory. Refused: a path that does not exist, a system
path, the project itself, and your home directory or anything above it:
read-only is not confidentiality, and egress is open. A path inside the
project works, and pins that part of the project read-only. A directory
containing the project works too, with a warning: the project inside it stays
writable, and everything else under it becomes readable.

--sandbox-rw PATH (or --sandbox-rw=PATH) mounts a host directory or file
read-write, the same way. It refuses everything --sandbox-ro does, and also
every hidden entry directly in your home (.ssh, .config, ...), ~/Library and
~/AppData: your host runs code from there at login, so a writable mount would
let the agent out of the sandbox. A path given to both flags is refused. A
directory containing the project works, with a warning: everything under it
becomes writable.

--sandbox-profile NAME (or --sandbox-profile=NAME) runs the session under a
second login. Each profile is its own config volume, so it has its own
account, settings and plugins, kept from one launch to the next and never
copied from another login. A name not used before starts a new, logged-out
profile, and the launch says so. Names are lowercase letters, digits and _,
at most 32 characters. "default" is the login used when no profile is named.
--sandbox-doctor lists the profiles.

Claude Code logins share what is recorded per project: memory, session
history, file checkpoints and plans. A directory therefore has one memory,
whichever login opens it. That is kept in the default login's volume, and
mounting it into a profile needs Docker Engine 26 or later; on an older one a
Claude profile refuses to start. Codex logins share nothing.

There is no --sandbox-tmux on native Windows; for detachable sessions, run
the sandbox from WSL instead (see WINDOWS.md, Route A). Nor is there a
--sandbox-docker: Docker Desktop's daemon cannot resolve this container's
/mnt/c/... paths, so bind mounts made inside the session would be empty. That
route works from WSL2 too.

--sandbox-runtime names the container runtime. The sandbox has a second one,
Apptainer, for Linux machines where Docker is not allowed; it does not run on
Windows, so here --sandbox-runtime docker is accepted and changes nothing,
and --sandbox-runtime apptainer (or SANDBOX_RUNTIME=apptainer) is an error.
To use Apptainer, run the sandbox from WSL2 (see WINDOWS.md).
--sandbox-host-services belongs to that runtime and is refused here too. It is
not --sandbox-apptainer, which lets the agent run Apptainer inside a session.

The project is mounted inside the container at the same path it has on the
host (C:\Users\you\repo becomes /mnt/c/Users/you/repo), so each project keeps
its own agent memory, session history and approvals. SANDBOX_WORKDIR overrides
that if you need the old fixed path.

Environment:
  SANDBOX_NO_UPDATE_CHECK=1   never check upstream for a newer sandbox
  SANDBOX_NO_GIT=1            pass no git identity or credential at all
  SANDBOX_GIT=1               same as --sandbox-git
  SANDBOX_GPU=1               same as --sandbox-gpu
  SANDBOX_NO_GPU=1            same as --sandbox-no-gpu
  SANDBOX_APPTAINER=1         same as --sandbox-apptainer
  SANDBOX_PROFILE=NAME        same as --sandbox-profile NAME; the flag wins,
                              and --sandbox-profile default overrides it
  SANDBOX_APPARMOR_PROFILE=N  with --sandbox-apptainer, the AppArmor profile to
                              run under, if not the default sandbox-userns
  SANDBOX_WORKDIR=/workspace  mount the project at this fixed path instead
                              (its agent state is then shared with every
                              other project run the same way)
  SANDBOX_ALLOW_HOME=1        start in your home directory, or above it, all the
                              same; the agent gets everything in it
"@
}

# Why this launch cannot go ahead, one line of text per element, or nothing.
#
# The sandbox has a second runtime, Apptainer, for Linux machines where Docker
# is not allowed. It does not run on Windows, so here the only runtime is
# Docker: naming it changes nothing, and naming Apptainer is an error, by the
# flag and by the variable alike. Nothing is ever started under a runtime
# other than the one that was named. --sandbox-host-services belongs to the
# Apptainer runtime and is refused for the same reason. A setting that came
# from the environment is named as the variable, so that whoever has it in a
# profile knows what to remove.
function Get-RuntimeRefusal {
    $rt = $script:SandboxRuntime
    $how = if ($script:RuntimeFromFlag) { '--sandbox-runtime' } else { 'SANDBOX_RUNTIME' }
    if ($rt -and $rt -cne 'docker' -and $rt -cne 'apptainer') {
        return @("$how names `"$rt`", which is not a runtime: it is docker or apptainer")
    }
    if ($rt -ceq 'apptainer') {
        if ($script:RuntimeFromFlag) {
            return @(
                '--sandbox-runtime=apptainer: the Apptainer runtime needs Linux, and this is native Windows.',
                '  Apptainer works under WSL2: install the sandbox there with the bash installer and',
                '  --runtime apptainer (see WINDOWS.md). Leave the flag out to use Docker here.')
        }
        return @(
            'SANDBOX_RUNTIME is set to apptainer, and the Apptainer runtime needs Linux: this is native Windows.',
            '  Apptainer works under WSL2: install the sandbox there with the bash installer and',
            '  --runtime apptainer (see WINDOWS.md). Remove the variable to use Docker here.')
    }
    if ($script:HostServices) {
        if ($script:HostServicesFromFlag) {
            return @(
                '--sandbox-host-services applies only to the Apptainer runtime, which needs Linux or WSL2.',
                '  A Docker session is not restricted that way: it needs nothing to reach services',
                '  on this machine.')
        }
        return @(
            'SANDBOX_HOST_SERVICES is set, and applies only to the Apptainer runtime, which needs Linux',
            '  or WSL2. A Docker session is not restricted that way: it needs nothing to reach',
            '  services on this machine. Remove the variable to start one.')
    }
    return @()
}

# The launcher's words as they were typed, where PowerShell was started to
# run this file (`pwsh -File`, which is what the .cmd shim does for cmd.exe).
#
# PowerShell reads what follows the file as it would read parameters, and a
# word that begins with a dash and has a colon in it is a name and a value to
# it: `--sandbox-ro=C:\data`, which is the form the help gives, arrives as
# `--sandbox-ro=C` and `\data`, and an agent's `--mcp-config=https://...`
# as two words. The process's own argument list has them whole, so that is
# read instead: everything after this file's name.
#
# Only there. A launcher typed in a PowerShell window, or started from a
# script with `&`, is given its words by PowerShell's own reading of that
# line, and the process's argument list is somebody else's. The two are told
# apart by what is at the bottom of the call stack: this file itself, when
# PowerShell was started to run it.
function Get-TypedWords {
    param([object[]]$Given)
    $self = $PSCommandPath
    $bottom = @(Get-PSCallStack)[-1]
    if ($self -and $bottom -and $bottom.ScriptName -eq $self) {
        $line = [Environment]::GetCommandLineArgs()
        $how = [StringComparison]::Ordinal
        if ($IsWindows) { $how = [StringComparison]::OrdinalIgnoreCase }
        for ($i = 1; $i -lt $line.Count; $i++) {
            $full = ''
            try { $full = [System.IO.Path]::GetFullPath($line[$i], [Environment]::CurrentDirectory) } catch { $full = '' }
            if ($full -and [string]::Equals($full, [System.IO.Path]::GetFullPath($self), $how)) {
                for ($j = $i + 1; $j -lt $line.Count; $j++) { $line[$j] }
                return
            }
        }
    }
    # Each word as it was given, one that is a list too: typed in a window,
    # `Read,Write` is one word holding two, and written out bare it becomes
    # two words: `--sandbox-ro d1,d2 -p x` would mount d1 and hand the agent
    # d2.
    foreach ($word in $Given) { , $word }
}

function Invoke-LauncherMain {
    Assert-PowerShell
    # The window this runs in may have either of these set otherwise. The
    # first decides whether a quote inside an argument reaches docker as part
    # of it; the second would make an error of a docker that answers "no such
    # image".
    $PSNativeCommandArgumentPassing = 'Standard'
    $PSNativeCommandUseErrorActionPreference = $false
    $rest = @(Get-TypedWords $args)
    # Consumed before the dispatch below, so the flags compose in any order and
    # still only count at the front: the loop stops at the first argument that
    # is not one of them, and everything after reaches the agent untouched.
    $script:SandboxGit = [bool]$env:SANDBOX_GIT
    $script:SandboxGpu = [bool]$env:SANDBOX_GPU
    $script:SandboxNoGpu = [bool]$env:SANDBOX_NO_GPU
    $script:SandboxApptainer = [bool]$env:SANDBOX_APPTAINER
    $script:ReadOnlyPaths = @()
    $script:ReadWritePaths = @()
    $script:SandboxProfile = "$env:SANDBOX_PROFILE"
    $script:SandboxRuntime = "$env:SANDBOX_RUNTIME"
    $script:RuntimeFromFlag = $false
    $script:HostServices = [bool]$env:SANDBOX_HOST_SERVICES
    $script:HostServicesFromFlag = $false
    while ($rest.Count -gt 0) {
        $a = $rest[0]
        if ($a -eq '--sandbox-runtime') {
            if ($rest.Count -lt 2 -or -not $rest[1]) { Stop-Launcher "--sandbox-runtime needs a name: docker or apptainer" }
            $script:SandboxRuntime = "$($rest[1])"; $script:RuntimeFromFlag = $true
            $rest = @($rest | Select-Object -Skip 2)
        } elseif ($a -like '--sandbox-runtime=*') {
            if ($a.Length -le 18) { Stop-Launcher "--sandbox-runtime needs a name: docker or apptainer" }
            $script:SandboxRuntime = $a.Substring(18); $script:RuntimeFromFlag = $true
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-host-services') {
            $script:HostServices = $true; $script:HostServicesFromFlag = $true
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-git') {
            $script:SandboxGit = $true
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-gpu') {
            # Each GPU flag clears the other, so the flag overrides the
            # opposite setting in the environment.
            $script:SandboxGpu = $true; $script:SandboxNoGpu = $false
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-no-gpu') {
            $script:SandboxNoGpu = $true; $script:SandboxGpu = $false
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-apptainer') {
            $script:SandboxApptainer = $true
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-ro') {
            if ($rest.Count -lt 2) { Stop-Launcher "--sandbox-ro needs a path" }
            $script:ReadOnlyPaths += $rest[1]
            $rest = @($rest | Select-Object -Skip 2)
        } elseif ($a -like '--sandbox-ro=*') {
            $script:ReadOnlyPaths += $a.Substring(13)
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-rw') {
            if ($rest.Count -lt 2) { Stop-Launcher "--sandbox-rw needs a path" }
            $script:ReadWritePaths += $rest[1]
            $rest = @($rest | Select-Object -Skip 2)
        } elseif ($a -like '--sandbox-rw=*') {
            $script:ReadWritePaths += $a.Substring(13)
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-profile') {
            # An empty name on the command line is a mistake, not a request
            # for the default login; only the environment may be empty.
            if ($rest.Count -lt 2 -or -not $rest[1]) { Stop-Launcher "--sandbox-profile needs a name" }
            $script:SandboxProfile = "$($rest[1])"
            $rest = @($rest | Select-Object -Skip 2)
        } elseif ($a -like '--sandbox-profile=*') {
            if ($a.Length -le 18) { Stop-Launcher "--sandbox-profile needs a name" }
            $script:SandboxProfile = $a.Substring(18)
            $rest = @($rest | Select-Object -Skip 1)
        } elseif ($a -eq '--sandbox-docker') {
            # There is no Docker-out-of-Docker on this route. Docker Desktop's
            # daemon runs in a Linux VM that cannot resolve this container's
            # /mnt/c/... paths, so a bind mount issued from inside the session
            # would silently mount an empty directory instead of the project —
            # a wrong answer, not an error. Under WSL2 the daemon and the
            # container agree on paths, and it works.
            Write-Note "--sandbox-docker is not supported on native Windows."
            Write-Note "  Docker Desktop's daemon runs in a Linux VM that cannot resolve this"
            Write-Note "  container's /mnt/c/... paths, so bind mounts made inside the session"
            Write-Note "  would silently be empty. Run the sandbox from WSL2 instead, where the"
            Write-Note "  daemon and the container agree on paths — see WINDOWS.md, Route A."
            exit 1
        } else { break }
    }
    if ($env:SANDBOX_DOCKER) {
        Write-Note "SANDBOX_DOCKER is set, but is ignored on native Windows; see WINDOWS.md"
    }
    # Only the environment can set both; neither reading is safe to guess.
    if ($script:SandboxGpu -and $script:SandboxNoGpu) {
        Stop-Launcher "SANDBOX_GPU and SANDBOX_NO_GPU are both set; pick one"
    }

    # "default" names the login that has no name, so that the flag can undo a
    # SANDBOX_PROFILE set in the environment.
    if ($script:SandboxProfile -ceq 'default') { $script:SandboxProfile = '' }
    if ($script:SandboxProfile -and -not (Test-ProfileName $script:SandboxProfile)) {
        Write-Note "`"$($script:SandboxProfile)`" is not a usable profile name"
        Stop-Launcher "  use lowercase letters, digits and _, starting with a letter or digit, at most 32 characters"
    }
    # Only now are the volumes known: the profile decides the config volume.
    Set-AgentVolumes

    $first = if ($rest.Count -gt 0) { $rest[0] } else { '' }
    # Before any docker command. Help, the version and an upgrade are not
    # held up by it, and doctor reports it and goes on. A name that is no
    # runtime's is another matter: there is no saying what a report or an
    # upgrade would be of, and it holds up everything but help and the
    # version, as in the shell launcher.
    $free = @('--sandbox-help', '--sandbox-version', '--sandbox-doctor', '--sandbox-upgrade')
    $rt = $script:SandboxRuntime
    if ($rt -and $rt -cne 'docker' -and $rt -cne 'apptainer') { $free = @('--sandbox-help', '--sandbox-version') }
    if ($first -notin $free) {
        $refused = @(Get-RuntimeRefusal)
        if ($refused.Count -gt 0) {
            foreach ($line in $refused) { Write-Note $line }
            exit 1
        }
    }
    # Before docker, git or gh is run for anything. Help and the version run
    # none of them, and an upgrade is the installer's to refuse.
    if ($first -notin @('--sandbox-help', '--sandbox-version', '--sandbox-upgrade')) { Assert-Programs }
    switch ($first) {
        '--sandbox-help'    { Show-LauncherUsage; exit 0 }
        '--sandbox-version' { Write-Host $SandboxVersion; exit 0 }
        '--sandbox-doctor'  { Show-Doctor; exit 0 }
        '--sandbox-list-profiles' { Show-Profiles; exit 0 }
        '--sandbox-delete-profile' {
            $n = if ($rest.Count -gt 1) { "$($rest[1])" } else { '' }
            $y = if ($rest.Count -gt 2) { "$($rest[2])" } else { '' }
            Remove-Profile -Name $n -Yes $y
        }
        '--sandbox-upgrade' { Invoke-Upgrade -Passthrough @($rest | Select-Object -Skip 1) }
    }
    # Resolve and refuse before anything slow or stateful (the image check, a
    # Codex rebuild): a bad path should fail at the prompt.
    $refusal = Get-WorkdirRefusal
    if (-not $refusal) { $refusal = Get-HomeRefusal }
    if ($refusal) { Stop-Launcher $refusal }
    $script:HostMountArgs = @(Get-HostMountArgs)
    Assert-DockerAndImage
    Test-SandboxUpdate
    Invoke-PreRun
    Invoke-Container -Passthrough $rest
}

# Called by Invoke-LauncherMain once it knows the login profile, and before
# anything asks for the image or a volume: the config
# volume is the login, so --sandbox-profile picks a different one.
function Set-AgentVolumes {
    $script:Image     = "codex-sandbox-$(Get-ImageUser)"
    $script:ConfigVol = Get-ConfigVolumeName
    $script:Volumes   = @($script:ConfigVol)
    $script:MountArgs = @('-v', "$($script:ConfigVol):/home/agent/.codex")
}

function Get-ProfileLoginStatus {
    param([string]$Volume)
    return @(& docker run --rm --cap-drop=ALL --security-opt=no-new-privileges `
        -v "${Volume}:/home/agent/.codex" $Image codex login status 2>&1 |
        ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } })
}

function Get-CodexSrcDir {
    if ($env:CODEX_SANDBOX_SRC) { return $env:CODEX_SANDBOX_SRC }
    $manifest = Join-Path (Get-StateDirPath) 'codex.manifest'
    if (Test-Path -LiteralPath $manifest) {
        foreach ($line in Get-Content -LiteralPath $manifest) {
            # Only a whole path: v1.8.1's installer recorded -SrcDir as it
            # was typed, and a relative one is the project's own directory
            # of that name, whose Dockerfile would be built as the image.
            if ($line -like 'src_dir=*' -and [System.IO.Path]::IsPathFullyQualified($line.Substring(8))) { return $line.Substring(8) }
        }
    }
    return (Join-Path (Get-SandboxHomeDir) 'codex-sandbox')
}

# Codex has no self-updater, so the launcher is where updates happen: ask the
# npm registry and rebuild only when the version actually changed, tracked by
# an image label so an up-to-date launch does no work at all.
function Invoke-PreRun {
    $latest = ''
    try {
        if ($env:SANDBOX_FAKE_NPM -eq 'fail') { throw 'npm unreachable' }
        elseif ($env:SANDBOX_FAKE_NPM) { $latest = $env:SANDBOX_FAKE_NPM }
        else { $latest = "$((Invoke-RestMethod -Uri 'https://registry.npmjs.org/@openai/codex/latest' -TimeoutSec 5 -ErrorAction Stop).version)".Trim() }
    } catch {
        Write-Note "npm version check failed; running the existing image"
        return
    }
    if (-not $latest) { return }

    $current = (& docker image inspect -f '{{index .Config.Labels "codex_version"}}' $Image 2>&1 | Out-String).Trim()
    if ($current -eq $latest) { return }

    $src = Get-CodexSrcDir
    if (-not (Test-Path -LiteralPath (Join-Path $src 'Dockerfile'))) {
        Write-Note "Codex $latest is available but no Dockerfile at $src; running the existing image"
        return
    }

    Write-Note "Codex $latest available (have: $(if ($current) { $current } else { 'none' })); rebuilding — this can take a minute..."
    $sha = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $src 'Dockerfile')).Hash.ToLower()
    # An image the installer built with -WithApptainer keeps its Apptainer
    # through this rebuild; the label is the record of that choice.
    $apptainerArgs = @()
    if (Test-ImageHasApptainer) {
        $apptainerArgs = @('--build-arg', 'WITH_APPTAINER=1', '--label', 'sandbox.apptainer=1')
    }
    # As old as it was, and on the images it was built on: this build replays all but
    # its last step.
    $base = (& docker image inspect -f '{{index .Config.Labels "sandbox.base_fetched"}}' $Image 2>$null | Out-String).Trim()
    $images = (& docker image inspect -f '{{index .Config.Labels "sandbox.base_images"}}' $Image 2>$null | Out-String).Trim()
    $baseArgs = @(Get-BaseArgs $images)
    & docker build -q `
        --build-arg "CODEX_VERSION=$latest" `
        --label "codex_version=$latest" `
        --label "sandbox.dockerfile_sha=$sha" `
        --label "sandbox.installer_version=$SandboxVersion" `
        --label "sandbox.base_fetched=$base" `
        --label "sandbox.base_images=$images" `
        @baseArgs `
        @apptainerArgs `
        -t $Image $src | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Note "now on Codex $latest" }
    else { Write-Note "rebuild failed; running the existing image" }
}

Invoke-LauncherMain @args
'@
$AssetShim = @'
@echo off
setlocal
set "NoDefaultCurrentDirectoryInExePath=1"
set "SANDBOX_PS1=%~dp0codex-sandbox.ps1"
where $PATH:pwsh >nul 2>nul
if errorlevel 1 goto nopwsh
rem Nothing above the exit line may change its length. Why is at the end.
rem The next line but one begins at a fixed byte of this file, for good.
rem --------------
pwsh -NoProfile -ExecutionPolicy Bypass -File "%SANDBOX_PS1%" %*
exit /b %ERRORLEVEL%
:nopwsh
>&2 echo sandbox: codex-sandbox needs PowerShell 7.3 or later, and there is no pwsh on PATH.
>&2 echo sandbox:   Install it with:  winget install --id Microsoft.PowerShell --source winget
>&2 echo sandbox:   then run codex-sandbox again, in a new terminal.
exit /b 1

rem Shim so `codex-sandbox` works from cmd.exe and never trips execution policy.
rem Installed by the agent-sandbox installer (v1.11.1).
rem
rem The exit line after the pwsh line begins at byte 390 of this file, and
rem has to in every release from now on. cmd.exe reads a batch file one
rem command at a time, by position, and opens the file again after each. An
rem upgrade replaces this file while a cmd.exe is still in the middle of it:
rem the one the upgrade was typed in, and any that has a session open. That
rem cmd.exe reads on in the new file from the position it had reached in
rem the old one. Every release up to v1.8.1 had reached byte 390, and this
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
'@
$AssetConfigToml = @'
# Codex autonomy inside the container. The container is the security
# boundary, so Codex's own OS-level sandbox is turned off and approvals
# are disabled. Seeded by the agent-sandbox installer (v1.11.1);
# your edits here are preserved across upgrades.
approval_policy = "never"
sandbox_mode = "danger-full-access"
'@

$script:CodexVersion = ''

function Invoke-AgentPreBuild {
    Install-AssetIfAbsent (Join-Path $script:SrcDirPath 'config.toml') $AssetConfigToml | Out-Null
    try {
        if ($env:SANDBOX_FAKE_NPM -eq 'fail') { throw 'npm unreachable' }
        elseif ($env:SANDBOX_FAKE_NPM) { $script:CodexVersion = $env:SANDBOX_FAKE_NPM }
        else {
            $script:CodexVersion = "$((Invoke-RestMethod -Uri 'https://registry.npmjs.org/@openai/codex/latest' -TimeoutSec 10 -ErrorAction Stop).version)".Trim()
        }
    } catch {
        Warn 'could not reach the npm registry; building with CODEX_VERSION=latest'
        $script:CodexVersion = ''
    }
    if (-not $script:CodexVersion) { return }
    Info "pinning Codex $script:CodexVersion into the image"
    # Re-running the installer is the documented upgrade path, so it has to
    # cover the Codex release too — not just the Dockerfile.
    if (Test-DockerImage $script:Image) {
        $current = Get-ImageLabel $script:Image 'codex_version'
        if ($current -and $current -ne $script:CodexVersion) {
            $script:ForceBuild = $true
            $script:ForceBuildReason = "Codex $current -> $script:CodexVersion"
        }
    }
}

function Get-AgentBuildArgs {
    if (-not $script:CodexVersion) { return @() }
    return @('--build-arg', "CODEX_VERSION=$script:CodexVersion", '--label', "codex_version=$script:CodexVersion")
}

# The failure this repo has hit most: a config.toml (or a whole volume) left
# root-owned, after which Codex cannot open its state DB. Docker Desktop hides
# ownership for Windows bind mounts, but named volumes are real Linux
# filesystems, so this still matters on this route.
function Invoke-AgentPostBuild {
    $vol = "codex-config-$(Get-VolumeUser)"
    if ($script:NoBuild -and -not (Test-DockerImage $script:Image)) {
        Warn 'skipping config.toml seeding (no image available)'
        return
    }
    $uid = Get-ImageAgentUid $script:Image
    $cfg = Join-Path $script:SrcDirPath 'config.toml'

    Step "Seeding config.toml into $vol"
    & docker run --rm --user 0:0 -v "${vol}:/cfg" $script:Image test -f /cfg/config.toml 2>&1 | Out-Null
    $present = ($LASTEXITCODE -eq 0)

    if ($script:Force) {
        # A copy of the login's own settings first, as keep_volume_config does.
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $kept = (& docker run --rm --user 0:0 -v "${vol}:/cfg" -v "${cfg}:/src/config.toml:ro" `
            $script:Image sh -c 'test ! -f /cfg/config.toml || cmp -s /cfg/config.toml /src/config.toml || { cp -p /cfg/config.toml "/cfg/config.toml.bak.$1" && echo saved; }' `
            sh $stamp 2>$null | Out-String)
        if ($LASTEXITCODE -ne 0) {
            Warn "could not keep a copy of the settings in $vol, so they are left as they are"
            return
        }
        if ($kept -match 'saved') {
            Warn "the settings in $vol were modified — yours are saved beside them, as ~/.codex/config.toml.bak.$stamp in a session"
        }
    }
    if ($script:Force -or -not $present) {
        & docker run --rm --user 0:0 -v "${vol}:/cfg" -v "${cfg}:/src/config.toml:ro" `
            $script:Image cp /src/config.toml /cfg/config.toml 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Warn "could not seed config.toml into $vol — Codex may prompt for approvals"
            return
        }
        Ok 'seeded config.toml'
    } else {
        Info 'config.toml already present in the volume — left alone'
    }

    & docker run --rm --user 0:0 -v "${vol}:/cfg" $script:Image chown -R "${uid}:${uid}" /cfg 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { Ok "volume contents owned by $uid (the image's agent user)" }
    else { Warn "could not set ownership on $vol; see the troubleshooting notes in MANUAL.md" }
}

function Show-AgentCheckExtra {
    $cfg = Join-Path $script:SrcDirPath 'config.toml'
    if (Test-Path -LiteralPath $cfg) { Write-Host "  config.toml         present ($cfg)" }
    else { Write-Host "  config.toml         missing" }
    if (Test-DockerImage $script:Image) {
        $v = Get-ImageLabel $script:Image 'codex_version'
        if (-not $v) { $v = 'unknown (built without a pin)' }
        Write-Host "  codex in image      $v"
    }
}

function Remove-AgentExtra {
    $cfg = Join-Path $script:SrcDirPath 'config.toml'
    if (Test-Path -LiteralPath $cfg) { Remove-Item -LiteralPath $cfg -Force; Ok "removed $cfg" }
}

function Show-NextSteps {
    Say ''
    Say 'Next steps'
    Write-PathStep
    Say '  1. Log in once — device code, approve at chatgpt.com from any device:'
    Say '       cd C:\code\some-project'
    Say '       codex-sandbox login --device-auth'
    Say ''
    Say '  2. Daily use, from any project directory (no flag needed — autonomy'
    Say '     comes from config.toml):'
    Say '       codex-sandbox'
    Say ''
    Say '  codex-sandbox --sandbox-help    for the sandbox-specific flags'
    Say "  $script:RepoUrl"
}

function Invoke-Main {
    if ($Help)    { Show-Usage; Stop-Installer 0 }
    if ($Version) { Write-Host $script:InstallerVersion; Stop-Installer 0 }
    Assert-Runtime $Runtime $script:RuntimeGiven

    $script:Force      = [bool]$Force
    $script:Yes        = [bool]$Yes
    $script:Purge      = [bool]$Purge
    $script:NoBuild    = [bool]$NoBuild
    $script:NoPathEdit = [bool]$NoPathEdit
    $script:Quiet      = [bool]$Quiet
    $script:PathWasEdited = $false
    $script:PrintPath = [bool]$PrintPath
    $script:PathNeedsReload = $false
    $script:PathExportLine = ''
    $script:ForceBuild = $false
    $script:ForceBuildReason = ''

    $home_ = Get-SandboxHome
    $script:BinDirPath = Get-InstallDir $Prefix 'bin_dir' (Join-Path $home_ 'bin')
    $script:SrcDirPath = Get-InstallDir $SrcDir 'src_dir' (Join-Path $home_ 'codex-sandbox')
    $script:Image      = "$script:ImageBasename-$(Get-ImageUser)"
    $script:WithApptainer = Resolve-Apptainer ([bool]$WithApptainer) ([bool]$WithoutApptainer)

    if ($Check)     { Stop-Installer (Invoke-Check) }
    if ($Uninstall) { Invoke-Uninstall; Stop-Installer 0 }
    Install-Sandbox
}

Invoke-Installer
