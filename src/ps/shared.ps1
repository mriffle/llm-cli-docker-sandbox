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
