# The PowerShell launchers on real Windows, under whichever PowerShell runs
# this: do they start, does a launch get as far as docker, is a docker that is
# not running reported, and does a git credential chosen by directory come out of
# the real git? Needs no docker and no login: a batch file stands in for docker,
# and one for a gh that nobody has logged in to. ASCII only: Windows PowerShell 5.1
# reads a file without a byte order mark in the machine's old code page.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$work = Join-Path ([IO.Path]::GetTempPath()) ('sbx-win-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $work 'proj') | Out-Null
$engine = (Get-Process -Id $PID).Path
# On Linux, for a look while editing, the parts with batch files are left out.
$onWindows = ($env:OS -eq 'Windows_NT')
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

    # Both stand-ins say something on stderr, as the real ones do. Under 5.1
    # that has ended the launcher.
    $bin = Join-Path $work 'bin'
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    [IO.File]::WriteAllText((Join-Path $bin 'gh.cmd'), "@echo no oauth token found 1>&2`r`n@exit /b 1`r`n")
    [IO.File]::WriteAllText((Join-Path $bin 'docker.cmd'), (@(
        '@echo off',
        'if defined FAKE_DOWN echo error during connect: this error may indicate that the docker daemon is not running 1>&2',
        'if defined FAKE_DOWN exit /b 1',
        'if "%1"=="volume" if "%2"=="inspect" echo Error response from daemon: no such volume 1>&2',
        'if "%1"=="volume" if "%2"=="inspect" exit /b 1',
        'if "%1"=="run" echo the session ran',
        'if "%1"=="run" exit /b 7',
        'exit /b 0') -join "`r`n") + "`r`n")
    $env:PATH = "$bin;$env:PATH"
    $env:SANDBOX_NO_GPU = '1'
    $claude = Join-Path $work 'claude-sandbox.ps1'
    Set-Location (Join-Path $work 'proj')
    if ($onWindows) {
        $ErrorActionPreference = 'Continue'
        $out = & $engine -NoProfile -ExecutionPolicy Bypass -File $claude --sandbox-git 2>&1 | Out-String
        $code = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($code -ne 7 -or $out -notmatch 'the session ran') { throw "a launch did not reach docker (exit $code): $out" }
        $env:FAKE_DOWN = '1'
        $ErrorActionPreference = 'Continue'
        $out = & $engine -NoProfile -ExecutionPolicy Bypass -File $claude 2>&1 | Out-String
        $code = $LASTEXITCODE
        $doc = & $engine -NoProfile -ExecutionPolicy Bypass -File $claude --sandbox-doctor 2>&1 | Out-String
        $ErrorActionPreference = 'Stop'
        Remove-Item Env:FAKE_DOWN
        if ($code -ne 1 -or $out -notmatch 'cannot reach the docker daemon') { throw "a docker that is down was not reported (exit $code): $out" }
        if ($doc -notmatch 'UNREACHABLE') { throw "doctor did not report a docker that is down: $doc" }
        Write-Host 'launch: reaches docker, and says when it cannot'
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
    foreach ($name in @('Invoke-Native', 'Set-ProcessVariable', 'Get-GitCredentialSettings', 'Get-GitCredential')) {
        . ([scriptblock]::Create((Get-FunctionText $tree $name)))
    }
    $before = (Get-ChildItem Env: | Where-Object { $_.Name -like 'GIT_*' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '|'
    # Under the launcher's own 'Stop', and in a console set to UTF-8 as well:
    # there 5.1 begins what it pipes to a program with a byte order mark.
    foreach ($utf8 in @($false, $true)) {
        if ($utf8) { try { [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch { Write-Host 'note: no console here to set to UTF-8' } }
        $got = @(Get-GitCredential 'example.invalid')
        if ($got.Count -ne 2 -or $got[1] -ne 'here') { throw "the credential for this directory did not come (UTF-8 console: $utf8): '$($got -join ' ')'" }
    }
    $after = (Get-ChildItem Env: | Where-Object { $_.Name -like 'GIT_*' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '|'
    if ($before -ne $after) { throw "the environment was not put back: $after" }
    Write-Host 'git credential by directory: ok'
} finally {
    Set-Location $repo
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
exit 0
