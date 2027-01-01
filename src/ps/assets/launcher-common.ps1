# --- shared launcher machinery (generated; see @@REPO_URL@@) ----------------

# @include ps/shared.ps1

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
# @include assets/seccomp-nested.json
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
