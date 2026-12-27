# Claude Code sandbox installer for native Windows (Route B).
#
#   irm @@RAW_BASE@@/install/claude.ps1 | iex
#
# Creates <home>\claude-sandbox\Dockerfile, launcher scripts in <home>\bin,
# a per-user image, and the named volumes that hold your login. Re-run to upgrade.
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
$script:InstallerVersion = '@@VERSION@@'
$script:RawBase          = '@@RAW_BASE@@'
$script:RepoUrl          = '@@REPO_URL@@'
$script:Agent            = 'claude'
$script:AgentName        = 'Claude Code'
$script:LauncherName     = 'claude-sandbox'
$script:ImageBasename    = 'claude-sandbox'
$script:VolumeBasenames  = @('claude-config', 'claude-local')

# @include ps/lib.ps1

# @embed assets/claude.Dockerfile AS AssetDockerfile
# @embed ps/assets/claude-sandbox.ps1 AS AssetLauncher
# @embed ps/assets/claude-sandbox.cmd AS AssetShim

function Show-NextSteps {
    Say ''
    Say 'Next steps'
    Write-PathStep
    Say "  1. Log in once — the token persists in claude-config-$(Get-VolumeUser):"
    Say '       cd C:\code\some-project'
    Say '       claude-sandbox'
    Say ''
    Say '  2. Accept the bypass-permissions dialog once, interactively:'
    Say '       claude-sandbox --dangerously-skip-permissions'
    Say ''
    Say '  3. Daily use, from any project directory:'
    Say '       claude-sandbox --dangerously-skip-permissions'
    Say ''
    Say '  claude-sandbox --sandbox-help    for the sandbox-specific flags'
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
    $script:SrcDirPath = Get-InstallDir $SrcDir 'src_dir' (Join-Path $home_ 'claude-sandbox')
    $script:Image      = "$script:ImageBasename-$(Get-ImageUser)"
    $script:WithApptainer = Resolve-Apptainer ([bool]$WithApptainer) ([bool]$WithoutApptainer)

    if ($Check)     { Stop-Installer (Invoke-Check) }
    if ($Uninstall) { Invoke-Uninstall; Stop-Installer 0 }
    Install-Sandbox
}

Invoke-Installer
