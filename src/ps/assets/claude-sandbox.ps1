# claude-sandbox.ps1 — run Claude Code sandboxed in the current directory.
#
# Installed by the agent-sandbox installer (v@@VERSION@@):
#   irm @@RAW_BASE@@/install/claude.ps1 | iex
# Edits here are backed up, not preserved, when you upgrade.
$ErrorActionPreference = 'Stop'

$SandboxVersion = '@@VERSION@@'
$RawBase        = '@@RAW_BASE@@'
$RepoUrl        = '@@REPO_URL@@'
$Agent          = 'claude'
$AgentBin       = 'claude'
$AgentName      = 'Claude Code'
$LauncherName   = 'claude-sandbox'

# @include ps/assets/launcher-common.ps1

# Called by Invoke-LauncherMain once it knows the login profile, and before
# anything asks for the image or a volume. The config
# volume is the login, so --sandbox-profile picks a different one; the volume
# holding the claude binary has no account in it and is shared by every profile.
#
# StoreVol is where the directories every login shares live: in the default
# login's volume, because that is where they already are. The shell launcher
# carries the full note on what is shared and why.
$script:SharedDirs = @('projects', 'file-history', 'plans', 'paste-cache')

function Set-AgentVolumes {
    $script:Image     = "claude-sandbox-$(Get-ImageUser)"
    $script:ConfigVol = Get-ConfigVolumeName
    $script:StoreVol  = "claude-config-$(Get-VolumeUser)"
    $script:LocalVol  = "claude-local-$(Get-VolumeUser)"
    $script:Volumes   = @($script:ConfigVol, $script:LocalVol)
    $script:MountArgs = @('-v', "$($script:ConfigVol):/home/agent/.claude", '-v', "$($script:LocalVol):/home/agent/.local")
}

# A profile's session gets each shared directory mounted over its own, out of
# the default login's volume. One directory at a time and never the volume
# itself: that would put the default login's credentials inside the session of
# another account. Docker refuses to mount a directory that is not there, so
# they are made first, by the agent user, on every launch.
function Initialize-AgentProfile {
    if (-not (Test-DockerSubpath)) {
        $api = Get-DockerApiVersion
        if (-not $api) { $api = 'unknown' }
        Write-Note "--sandbox-profile: a Claude Code login shares its project memory with your other"
        Write-Note "  logins, by mounting one directory of a volume. That needs Docker Engine 26"
        Write-Note "  (API $($script:DockerSubpathApi)) or later, and this docker speaks API $api."
        Stop-Launcher "  upgrade docker to use a profile; the default login works as it is"
    }
    & docker volume inspect $script:StoreVol 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        & docker volume create $script:StoreVol 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { Stop-Launcher "could not create the docker volume $($script:StoreVol)" }
    }
    $out = (& docker run --rm --cap-drop=ALL --security-opt=no-new-privileges `
        -v "$($script:StoreVol):/home/agent/.claude" $Image `
        sh -c "cd /home/agent/.claude && mkdir -p $($script:SharedDirs -join ' ')" 2>&1 |
        ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } |
        Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        if ($out) { [Console]::Error.WriteLine($out) }
        Stop-Launcher "could not prepare the shared project store in $($script:StoreVol) (see $LauncherName --sandbox-doctor)"
    }
    foreach ($dir in $script:SharedDirs) {
        $script:MountArgs += @('--mount', "type=volume,src=$($script:StoreVol),dst=/home/agent/.claude/$dir,volume-subpath=$dir")
    }
}

# The binary volume is mounted too, or the entrypoint would find no claude in
# it and install one before answering.
function Get-ProfileLoginStatus {
    param([string]$Volume)
    return @(& docker run --rm --cap-drop=ALL --security-opt=no-new-privileges `
        -v "${Volume}:/home/agent/.claude" -v "$($script:LocalVol):/home/agent/.local" `
        $Image claude auth status --text 2>&1 |
        ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } })
}

Invoke-LauncherMain @args
