# The PowerShell launchers on real Windows, under whichever PowerShell runs
# this: do they start, and does a git credential chosen by directory come out of
# the real git? Needs no docker and no login. ASCII only: Windows PowerShell 5.1
# reads a file without a byte order mark in the machine's old code page.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$work = Join-Path ([IO.Path]::GetTempPath()) ('sbx-win-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $work 'proj') | Out-Null
$engine = (Get-Process -Id $PID).Path
Write-Host "PowerShell $($PSVersionTable.PSVersion)"

function Get-Tree([string]$Text) {
    $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errs)
    if ($errs) { throw "does not parse: $($errs[0].Message)" }
    return $ast
}
function Get-FunctionText($Ast, [string]$Name) {
    $f = $Ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }.GetNewClosure(), $true)
    if (-not $f) { throw "no function $Name" }
    return $f.Extent.Text
}

try {
    $env:SANDBOX_STATE_DIR = Join-Path $work 'state'
    $env:SANDBOX_NO_UPDATE_CHECK = '1'
    $want = ([IO.File]::ReadAllText((Join-Path $repo 'VERSION'))).Trim()
    foreach ($agent in @('claude', 'codex')) {
        # The launcher as the installer writes it, by the installer's own code.
        $ast = Get-Tree ([IO.File]::ReadAllText((Join-Path $repo "install\$agent.ps1"), [Text.Encoding]::UTF8))
        $asset = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$AssetLauncher' }, $true)
        . ([scriptblock]::Create($asset.Extent.Text))
        . ([scriptblock]::Create((Get-FunctionText $ast 'Get-LauncherText')))
        . ([scriptblock]::Create((Get-FunctionText $ast 'Write-AtomicText')))
        $file = Join-Path $work "$agent-sandbox.ps1"
        Write-AtomicText $file (Get-LauncherText)

        $v = (& $engine -NoProfile -ExecutionPolicy Bypass -File $file --sandbox-version | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $v -ne $want) { throw "$agent launcher: --sandbox-version gave '$v' (exit $LASTEXITCODE), expected '$want'" }
        $h = & $engine -NoProfile -ExecutionPolicy Bypass -File $file --sandbox-help | Out-String
        if ($LASTEXITCODE -ne 0 -or $h -notmatch '--sandbox-profile') { throw "$agent launcher: --sandbox-help failed (exit $LASTEXITCODE)" }
        Write-Host "$agent launcher: starts"
    }

    # A git configuration of this script's own: two accounts, one of them for
    # the project's directory, as someone with a work and a private login has.
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $env:GIT_CONFIG_GLOBAL = Join-Path $work 'gitconfig'
    $proj = (Join-Path $work 'proj')
    Set-Location $proj
    & git init -q .
    $slashes = ((& git rev-parse --show-toplevel | Out-String).Trim())
    $one = '!f(){ echo username=ada; echo password=everywhere; }; f'
    $two = '!f(){ echo username=ada; echo password=here; }; f'
    [IO.File]::WriteAllText((Join-Path $work 'here.inc'), "[credential]`n`thelper =`n`thelper = `"$two`"`n")
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[credential]`n`thelper = `"$one`"`n[includeIf `"gitdir/i:$slashes/`"]`n`tpath = here.inc`n")
    # And one the project names, which must not be run.
    & git config credential.helper '!f(){ echo username=u; echo password=planted; }; f'

    $tree = Get-Tree ([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8))
    foreach ($name in @('Set-ProcessVariable', 'Get-GitCredentialSettings', 'Get-GitCredential')) {
        . ([scriptblock]::Create((Get-FunctionText $tree $name)))
    }
    $before = (Get-ChildItem Env: | Where-Object { $_.Name -like 'GIT_*' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '|'
    $ErrorActionPreference = 'Continue'
    $got = @(Get-GitCredential 'example.invalid')
    $ErrorActionPreference = 'Stop'
    if ($got.Count -ne 2 -or $got[1] -ne 'here') { throw "the credential for this directory did not come: '$($got -join ' ')'" }
    $after = (Get-ChildItem Env: | Where-Object { $_.Name -like 'GIT_*' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '|'
    if ($before -ne $after) { throw "the environment was not put back: $after" }
    Write-Host 'git credential by directory: ok'
} finally {
    Set-Location $repo
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
exit 0
