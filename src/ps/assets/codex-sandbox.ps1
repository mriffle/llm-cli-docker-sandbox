# codex-sandbox.ps1 — run Codex CLI sandboxed in the current directory.
#
# Installed by the agent-sandbox installer (v@@VERSION@@):
#   irm @@RAW_BASE@@/install/codex.ps1 | iex
# Edits here are backed up, not preserved, when you upgrade.
#
# Autonomy comes from Codex's configuration inside the container, not a flag:
# /etc/codex/config.toml in the image sets it for every login, and
# ~/.codex/config.toml in the config volume overrides it.
$ErrorActionPreference = 'Stop'

$SandboxVersion = '@@VERSION@@'
$RawBase        = '@@RAW_BASE@@'
$RepoUrl        = '@@REPO_URL@@'
$Agent          = 'codex'
$AgentBin       = 'codex'
$AgentName      = 'Codex CLI'
$LauncherName   = 'codex-sandbox'

# @include ps/assets/launcher-common.ps1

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
