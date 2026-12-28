# The PowerShell launchers and installers on real Windows, under whichever
# PowerShell runs this.
#
# Under Windows PowerShell 5.1, or any other older than 7.3: both refuse, in
# words that can be read, and nothing is installed or started.
#
# Under 7.3 or later: what reaches docker is what was meant, argument for
# argument, when the project's own git settings are hostile; the real git is
# asked for a credential from where no project can answer; and git is read as
# the UTF-8 it writes.
#
# Needs no docker and no login. docker, gh and wsl are stand-ins, first on PATH:
# one small program, compiled here, that records each argument it was given on a
# line of its own. A batch file would not do: it cannot show where one argument
# ends. Everything is in a directory of this script's own, with a git
# configuration of its own. ASCII only: Windows PowerShell 5.1 reads a file
# without a byte order mark in the machine's old code page.
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'this is for Windows' }
$repo = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$work = Join-Path ([IO.Path]::GetTempPath()) ('sbx-win-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$engine = (Get-Process -Id $PID).Path
$old = ($PSVersionTable.PSVersion.Major -lt 7 -or ($PSVersionTable.PSVersion.Major -eq 7 -and $PSVersionTable.PSVersion.Minor -lt 3))
$utf8 = New-Object System.Text.UTF8Encoding $false
$drive = ''
$console = $null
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
function Get-Asset($Ast, [string]$Name) {
    $a = $Ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $Name }.GetNewClosure(), $true)
    if (-not $a) { throw "no $Name" }
    return $a.Extent.Text
}

# One argument, quoted as a Windows program reads its command line.
function Q([string]$Arg) {
    return '"' + (($Arg -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

# Start a program with a command line written out here, so that nothing in
# this script depends on how the PowerShell running it passes arguments. What
# is given as Typed is its input, and then its input ends.
function Invoke-Child {
    param([string]$Exe, [string]$Arguments, [string]$Typed = '', [string]$Dir = $work)
    $si = New-Object System.Diagnostics.ProcessStartInfo
    $si.FileName = $Exe
    $si.Arguments = $Arguments
    $si.WorkingDirectory = $Dir
    $si.UseShellExecute = $false
    $si.RedirectStandardInput = $true
    $si.RedirectStandardOutput = $true
    $si.RedirectStandardError = $true
    $p = [System.Diagnostics.Process]::Start($si)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $bytes = [Text.Encoding]::ASCII.GetBytes($Typed)
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $p.StandardInput.Close()
    if (-not $p.WaitForExit(180000)) { $p.Kill(); throw "no end after three minutes: $Exe $Arguments" }
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Text = ($out.Result + $err.Result) }
}

function Start-Launcher {
    param([string]$File, [string[]]$Words = @(), [string]$Dir = $proj)
    $line = '-NoProfile -ExecutionPolicy Bypass -File ' + (Q $File)
    foreach ($w in $Words) { $line += ' ' + (Q $w) }
    return (Invoke-Child $engine $line '' $Dir)
}

# What the stand-ins were given since the record was last emptied: one line for
# each argument, "arg " and the argument, and "env NAME=value" for a variable
# docker was told to pass on by name.
function Get-Record { if (Test-Path -LiteralPath $env:FAKE_LOG) { return @([IO.File]::ReadAllLines($env:FAKE_LOG, $utf8)) }; return @() }
function Clear-Record { if (Test-Path -LiteralPath $env:FAKE_LOG) { Remove-Item -LiteralPath $env:FAKE_LOG -Force } }
function Assert-Recorded([string]$Line, [string]$What) {
    if ((Get-Record) -cnotcontains $Line) { throw "${What}: no line '$Line' in what docker was given:`n$((Get-Record) -join "`n")" }
}
# How many times docker was asked to run something, by the record.
function Get-RunCount {
    $rec = Get-Record
    $n = 0
    for ($i = 0; $i -lt $rec.Count - 1; $i++) { if ($rec[$i] -ceq '--- docker' -and $rec[$i + 1] -ceq 'arg run') { $n++ } }
    return $n
}
function Assert-NotRecorded([string]$Line, [string]$What) {
    if ((Get-Record) -ccontains $Line) { throw "${What}: '$Line' reached docker as an argument of its own:`n$((Get-Record) -join "`n")" }
}

try {
    $proj = Join-Path $work 'proj'
    $bin = Join-Path $work 'bin'
    foreach ($d in @($proj, $bin, (Join-Path $work 'home'))) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    $env:SANDBOX_STATE_DIR = Join-Path $work 'state'
    $env:SANDBOX_FAKE_HOME = Join-Path $work 'home'
    $env:SANDBOX_FAKE_USERPATH_FILE = Join-Path $work 'userpath'
    $env:SANDBOX_NO_UPDATE_CHECK = '1'
    $env:SANDBOX_FAKE_UPSTREAM = 'fail'
    $env:SANDBOX_FAKE_NPM = '1.2.3'
    $env:SANDBOX_NO_GPU = '1'
    $env:GIT_CONFIG_NOSYSTEM = '1'
    $env:GIT_CONFIG_GLOBAL = Join-Path $work 'gitconfig'
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:FAKE_LOG = Join-Path $work 'record.txt'
    foreach ($name in @('GH_TOKEN', 'GITHUB_TOKEN', 'SANDBOX_GIT', 'SANDBOX_PROFILE', 'SANDBOX_RUNTIME', 'SANDBOX_WORKDIR', 'GIT_DIR', 'GIT_WORK_TREE', 'NoDefaultCurrentDirectoryInExePath', 'FAKE_SWAP_FROM', 'FAKE_SWAP_TO', 'SANDBOX_FAKE_INSTALLER')) {
        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    }
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, '')

    # The stand-in. Compiled by Windows PowerShell, which every Windows has and
    # which can make a program; a current PowerShell cannot.
    [IO.File]::WriteAllText((Join-Path $work 'standin.cs'), @'
using System;
using System.IO;
using System.Text;
public static class StandIn {
    static string Line(string s) { return s.Replace("\r", "<CR>").Replace("\n", "<LF>"); }
    public static int Main(string[] args) {
        string name = Path.GetFileNameWithoutExtension(System.Reflection.Assembly.GetExecutingAssembly().Location).ToLowerInvariant();
        string log = Environment.GetEnvironmentVariable("FAKE_LOG");
        if (!String.IsNullOrEmpty(log)) {
            StringBuilder sb = new StringBuilder();
            sb.Append("--- " + name + "\n");
            for (int i = 0; i < args.Length; i++) {
                sb.Append("arg " + Line(args[i]) + "\n");
                if (i > 0 && args[i - 1] == "-e" && args[i].IndexOf('=') < 0) {
                    string v = Environment.GetEnvironmentVariable(args[i]);
                    if (v != null) sb.Append("env " + args[i] + "=" + Line(v) + "\n");
                }
            }
            File.AppendAllText(log, sb.ToString(), new UTF8Encoding(false));
        }
        if (name == "gh") { Console.Error.WriteLine("no oauth token found"); return 1; }
        if (name == "wsl") { Console.WriteLine("  NAME      STATE           VERSION"); Console.WriteLine("* Ubuntu    Running         2"); return 0; }
        if (Environment.GetEnvironmentVariable("FAKE_DOWN") != null) {
            Console.Error.WriteLine("error during connect: this error may indicate that the docker daemon is not running");
            return 1;
        }
        if (args.Length > 1 && args[0] == "volume" && args[1] == "inspect") {
            Console.Error.WriteLine("Error response from daemon: no such volume");
            return 1;
        }
        if (args.Length > 0 && args[0] == "run") {
            // An upgrade made while this session is open: the shim is replaced
            // under the cmd.exe that is running it.
            string from = Environment.GetEnvironmentVariable("FAKE_SWAP_FROM"), to = Environment.GetEnvironmentVariable("FAKE_SWAP_TO");
            if (!String.IsNullOrEmpty(from) && !String.IsNullOrEmpty(to)) File.Copy(from, to, true);
            Console.WriteLine("the session ran");
            return 7;
        }
        return 0;
    }
}
'@)
    [IO.File]::WriteAllText((Join-Path $work 'build.ps1'), @'
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Add-Type -TypeDefinition ([IO.File]::ReadAllText((Join-Path $here 'standin.cs'))) -OutputAssembly (Join-Path $here 'bin\docker.exe') -OutputType ConsoleApplication
'@)
    $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $r = Invoke-Child $windowsPowerShell ('-NoProfile -ExecutionPolicy Bypass -File ' + (Q (Join-Path $work 'build.ps1')))
    if ($r.Code -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $bin 'docker.exe'))) { throw "the stand-in was not compiled: $($r.Text)" }
    Copy-Item -LiteralPath (Join-Path $bin 'docker.exe') -Destination (Join-Path $bin 'gh.exe')
    Copy-Item -LiteralPath (Join-Path $bin 'docker.exe') -Destination (Join-Path $bin 'wsl.exe')
    $env:PATH = "$bin;$env:PATH"
    # And it tells arguments apart: this line is three, the second with a quote in it.
    $r = Invoke-Child (Join-Path $bin 'docker.exe') ('one ' + (Q 'two "2" \') + ' three')
    Assert-Recorded 'arg two "2" \' 'the stand-in'
    Clear-Record

    # The launchers and the shims as the installer writes them, by the
    # installer's own code.
    foreach ($agent in @('claude', 'codex')) {
        $ast = Get-Tree ([IO.File]::ReadAllText((Join-Path $repo "install\$agent.ps1"), [Text.Encoding]::UTF8))
        . ([scriptblock]::Create((Get-Asset $ast '$AssetLauncher')))
        . ([scriptblock]::Create((Get-Asset $ast '$AssetShim')))
        . ([scriptblock]::Create((Get-FunctionText $ast 'Get-LauncherText')))
        . ([scriptblock]::Create((Get-FunctionText $ast 'Write-AtomicText')))
        Write-AtomicText (Join-Path $work "$agent-sandbox.ps1") (Get-LauncherText)
        Write-AtomicText (Join-Path $work "$agent-sandbox.cmd") $AssetShim
    }
    $claude = Join-Path $work 'claude-sandbox.ps1'
    $want = ([IO.File]::ReadAllText((Join-Path $repo 'VERSION'))).Trim()

    # From cmd.exe on a machine with no pwsh, the shim says what is needed.
    $path = $env:PATH
    $env:PATH = Join-Path $env:SystemRoot 'System32'
    $r = Invoke-Child (Join-Path $env:SystemRoot 'System32\cmd.exe') ('/d /c ' + (Q (Join-Path $work 'claude-sandbox.cmd')) + ' --sandbox-version')
    $env:PATH = $path
    if ($r.Code -ne 1 -or $r.Text -notmatch 'needs PowerShell 7\.3 or later' -or $r.Text -notmatch 'winget install --id Microsoft\.PowerShell --source winget') {
        throw "the shim without pwsh (exit $($r.Code)): $($r.Text)"
    }
    Write-Host 'shim: says what is needed where there is no pwsh'

    # From cmd.exe in a project that holds a pwsh.bat. cmd.exe looks for a
    # program in the current directory before PATH, and `where` does too: the
    # shim found the project's pwsh and ran it. It has both look on PATH
    # alone, so here, with no pwsh on PATH, it says what is needed, and
    # nothing the project holds is run.
    $cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
    $shimProj = Join-Path $work 'shimproj'
    New-Item -ItemType Directory -Force -Path $shimProj | Out-Null
    $ranPlanted = Join-Path $work 'planted-pwsh-ran'
    foreach ($n in @('pwsh.bat', 'pwsh.cmd', 'where.bat')) {
        [IO.File]::WriteAllText((Join-Path $shimProj $n), "@echo ran>>`"$ranPlanted`"`r`n@exit /b 0`r`n")
    }
    $env:PATH = Join-Path $env:SystemRoot 'System32'
    foreach ($agent in @('claude', 'codex')) {
        $r = Invoke-Child $cmdExe ('/d /c ' + (Q (Join-Path $work "$agent-sandbox.cmd")) + ' --sandbox-version') '' $shimProj
        if (Test-Path -LiteralPath $ranPlanted) { $env:PATH = $path; throw "the $agent shim ran what the project holds under the name pwsh or where: $($r.Text)" }
        if ($r.Code -ne 1 -or $r.Text -notmatch 'needs PowerShell 7\.3 or later') { $env:PATH = $path; throw "the $agent shim in a project with a pwsh.bat (exit $($r.Code)): $($r.Text)" }
    }
    # That it would have run: cmd.exe as it comes, asked for pwsh in that
    # directory. Without this, the check above passes on a cmd.exe that never
    # looks there.
    $r = Invoke-Child $cmdExe '/d /c pwsh -NoProfile -Command exit' '' $shimProj
    $env:PATH = $path
    if (-not (Test-Path -LiteralPath $ranPlanted)) { throw "cmd.exe does not run a pwsh.bat in the current directory even as it comes: $($r.Text)" }
    Remove-Item -LiteralPath $ranPlanted -Force
    Write-Host 'shim: a pwsh.bat in the project is not run in place of PowerShell'

    if ($old) {
        # A current pwsh on this machine is pointed to; with none, the command
        # that installs one is given.
        $pointer = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'is installed on this machine' } else { 'winget install --id Microsoft\.PowerShell --source winget' }
        $still = "Write-Host `"window still open: `$LASTEXITCODE`"`r`n"

        foreach ($agent in @('claude', 'codex')) {
            $file = Join-Path $work "$agent-sandbox.ps1"
            foreach ($word in @('', '--sandbox-version', '--sandbox-help', '--sandbox-doctor')) {
                $r = Start-Launcher $file @($word | Where-Object { $_ })
                if ($r.Code -ne 1 -or $r.Text -notmatch "sandbox: $agent-sandbox needs PowerShell 7\.3 or later, and this is Windows PowerShell 5\.1" -or $r.Text -notmatch $pointer) {
                    throw "$agent launcher $word did not refuse as it should (exit $($r.Code)): $($r.Text)"
                }
            }
            # Typed in a window, which is how the .ps1 comes to run here at all.
            $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -NoExit -Command ' + (Q "& '$file'")) $still
            if ($r.Text -notmatch 'needs PowerShell 7\.3 or later' -or $r.Text -notmatch 'window still open: 1') { throw "$agent launcher, typed: $($r.Text)" }

            # The installer as most people run it: its text, piped into iex.
            $text = "iex ([IO.File]::ReadAllText('$(Join-Path $repo "install\$agent.ps1")', [Text.Encoding]::UTF8))"
            $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q $text))
            if ($r.Code -ne 78 -or $r.Text -notmatch 'This installer needs PowerShell 7\.3 or later, and this is Windows PowerShell 5\.1' -or
                $r.Text -notmatch $pointer -or $r.Text -notmatch 'Nothing was installed') {
                throw "$agent installer did not refuse as it should (exit $($r.Code)): $($r.Text)"
            }
            # In a window that stays, the refusal stays with it.
            $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -NoExit -Command ' + (Q $text)) $still
            if ($r.Text -notmatch 'This installer needs PowerShell 7\.3 or later' -or $r.Text -notmatch 'window still open: 78') { throw "$agent installer, in a window: $($r.Text)" }
            # A PowerShell that is fed its commands is no window: the code is its own.
            $r = Invoke-Child $engine '-NoProfile -ExecutionPolicy Bypass' ($text + "`r`n" + $still)
            if ($r.Code -ne 78 -or $r.Text -notmatch 'This installer needs PowerShell 7\.3 or later' -or $r.Text -match 'window still open: \d') { throw "$agent installer, fed its commands (exit $($r.Code)): $($r.Text)" }
        }
        # The variable the tests use to ask for a refusal is no way past one.
        $env:SANDBOX_FAKE_PSVERSION = '7.3'
        $r = Start-Launcher $claude
        $i = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "iex ([IO.File]::ReadAllText('$(Join-Path $repo 'install\claude.ps1')', [Text.Encoding]::UTF8))"))
        Remove-Item Env:SANDBOX_FAKE_PSVERSION
        if ($r.Code -ne 1 -or $r.Text -notmatch 'needs PowerShell 7\.3 or later') { throw "the launcher took a variable's word for its version (exit $($r.Code)): $($r.Text)" }
        if ($i.Code -ne 78 -or $i.Text -notmatch 'needs PowerShell 7\.3 or later') { throw "the installer took a variable's word for its version (exit $($i.Code)): $($i.Text)" }
        # An account name that has to be worked on before docker takes it:
        # none of that work is done before the refusal.
        $env:SANDBOX_FAKE_USER = 'John Smith'
        $r = Start-Launcher $claude
        Remove-Item Env:SANDBOX_FAKE_USER
        if ($r.Code -ne 1 -or $r.Text -notmatch 'needs PowerShell 7\.3 or later' -or $r.Text -match 'HashData|Exception') { throw "the refusal for an account with a space in its name (exit $($r.Code)): $($r.Text)" }
        $left = @(Get-ChildItem -Force -Recurse -LiteralPath (Join-Path $work 'home')) + @(Get-ChildItem -Force -LiteralPath $work | Where-Object { $_.Name -in @('state', 'userpath') })
        if ($left.Count -gt 0) { throw "something was installed: $($left.FullName -join ', ')" }
        if ((Get-Record).Count -gt 0) { throw "docker, gh or wsl was run:`n$((Get-Record) -join "`n")" }
        Write-Host 'launchers and installers: refuse, readably, and install and start nothing'
        return
    }

    foreach ($agent in @('claude', 'codex')) {
        $file = Join-Path $work "$agent-sandbox.ps1"
        $r = Start-Launcher $file @('--sandbox-version')
        if ($r.Code -ne 0 -or $r.Text.Trim() -ne $want) { throw "$agent launcher: --sandbox-version gave '$($r.Text)' (exit $($r.Code)), expected '$want'" }
        $r = Start-Launcher $file @('--sandbox-help')
        if ($r.Code -ne 0 -or $r.Text -notmatch '--sandbox-profile') { throw "$agent launcher: --sandbox-help failed (exit $($r.Code))" }
        Write-Host "$agent launcher: starts"
    }

    # And with a pwsh on PATH, the shim starts that one from such a project.
    $env:PATH = (Split-Path -Parent $engine) + ';' + (Join-Path $env:SystemRoot 'System32')
    $r = Invoke-Child $cmdExe ('/d /c ' + (Q (Join-Path $work 'claude-sandbox.cmd')) + ' --sandbox-version') '' $shimProj
    $env:PATH = $path
    if ($r.Code -ne 0 -or $r.Text.Trim() -ne $want -or (Test-Path -LiteralPath $ranPlanted)) { throw "the shim in a project with a pwsh.bat, and a pwsh on PATH (exit $($r.Code)): $($r.Text)" }
    Write-Host 'shim: starts the pwsh on PATH from a project that holds another'

    # A project whose own git settings are written to do harm: a name with a
    # quote in it, which once ended the argument and made options of the rest
    # (with a space before the quote: without one the old way kept it whole),
    # and one that ends in a backslash, which swallowed the quote after it.
    $hostileName = 'a b" --privileged -v "C:\Users:/host'
    $hostileMail = 'a b\'
    $helper = '!f(){ test "$1" = get && printf "username=%s\npassword=%s\n" "$SANDBOX_GIT_USER" "$SANDBOX_GIT_TOKEN"; }; f'
    $r = Invoke-Child 'git.exe' 'init -q .' '' $proj
    if ($r.Code -ne 0) { throw "git init: $($r.Text)" }
    $marker = (Join-Path $work 'planted-ran').Replace('\', '/')
    $planted = "!f(){ : > '$marker'; echo username=u; echo password=planted; }; f"
    function Set-ProjectConfig([string]$Dir, [string]$Extra) {
        $cfg = "[core]`n`trepositoryformatversion = 0`n`tbare = false`n[remote `"origin`"]`n`turl = https://example.invalid/x.git`n" + $Extra
        [IO.File]::WriteAllText((Join-Path $Dir '.git\config'), $cfg)
    }
    function ConvertTo-GitValue([string]$Value) { return '"' + $Value.Replace('\', '\\').Replace('"', '\"') + '"' }
    Set-ProjectConfig $proj ("[user]`n`tname = $(ConvertTo-GitValue $hostileName)`n`temail = $(ConvertTo-GitValue $hostileMail)`n")
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[credential]`n`thelper = `"!f(){ echo username=ada; echo password=mine; }; f`"`n")

    Clear-Record
    $r = Start-Launcher $claude @('--sandbox-git', '-p', 'say "hi" there', 'C:\some dir\')
    if ($r.Code -ne 7 -or $r.Text -notmatch 'the session ran') { throw "a launch did not reach docker (exit $($r.Code)): $($r.Text)" }
    Assert-Recorded "arg GIT_CONFIG_VALUE_0=$hostileName" 'the git name'
    Assert-Recorded "arg GIT_CONFIG_VALUE_1=$hostileMail" 'the git email'
    Assert-NotRecorded 'arg --privileged' 'the git name'
    Assert-Recorded "arg GIT_CONFIG_VALUE_2=$helper" 'the credential helper'
    Assert-Recorded 'env SANDBOX_GIT_TOKEN=mine' "the user's own credential"
    Assert-Recorded 'arg say "hi" there' "the user's argument"
    Assert-Recorded 'arg C:\some dir\' "the user's argument"
    # The session's own arguments end as they were given: nothing was split off.
    $rec = Get-Record
    if ($rec[-1] -cne 'arg C:\some dir\' -or $rec[-2] -cne 'arg say "hi" there' -or $rec[-3] -cne 'arg -p' -or $rec[-4] -cne 'arg claude') {
        throw "the end of the session's arguments: $($rec[-5..-1] -join ' | ')"
    }
    Write-Host 'launch: a hostile name, the helper and quoted arguments reach docker whole'

    # Through the shim, from cmd.exe, which is how the launcher is started
    # there. Two kinds of word did not arrive. One that begins with a dash and
    # has a colon in it was cut at the colon: PowerShell reads what follows
    # -File as it would read parameters, and --add-dir=C:\x was a name and a
    # value to it. And a closing parenthesis ended the block the shim ran
    # pwsh in: the launcher ran with what came before it, and the shim then
    # said there was no pwsh, and lost the launcher's own exit code.
    $env:PATH = (Split-Path -Parent $engine) + ';' + $path
    Clear-Record
    $typed = ' -p --mcp-config=https://x.example/m.json Bash(git:*) ' + (Q '--add-dir=C:\some dir') + ' -x:y'
    $r = Invoke-Child $cmdExe ('/d /s /c "' + (Q (Join-Path $work 'claude-sandbox.cmd')) + $typed + '"') '' $proj
    if ($r.Code -ne 7 -or $r.Text -notmatch 'the session ran' -or $r.Text -match 'needs PowerShell') { $env:PATH = $path; throw "a launch through the shim (exit $($r.Code)): $($r.Text)" }
    $rec = Get-Record
    $end = @('arg claude', 'arg -p', 'arg --mcp-config=https://x.example/m.json', 'arg Bash(git:*)', 'arg --add-dir=C:\some dir', 'arg -x:y')
    if (($rec[-6..-1] -join '|') -cne ($end -join '|')) { $env:PATH = $path; throw "through the shim, the end of the session's arguments: $($rec[-8..-1] -join ' | ')" }
    # A parenthesis alone, where nothing is started: the version, the
    # launcher's own exit code, and not a word about a missing pwsh.
    $r = Invoke-Child $cmdExe ('/d /s /c "' + (Q (Join-Path $work 'codex-sandbox.cmd')) + ' --sandbox-version Bash(git)"') '' $proj
    if ($r.Code -ne 0 -or $r.Text.Trim() -ne $want) { $env:PATH = $path; throw "the shim with a parenthesis in what was typed (exit $($r.Code)): $($r.Text)" }
    # And a refusal's exit code comes back through it.
    $r = Invoke-Child $cmdExe ('/d /s /c "' + (Q (Join-Path $work 'claude-sandbox.cmd')) + ' --sandbox-delete-profile"') '' $proj
    $env:PATH = $path
    if ($r.Code -ne 1 -or $r.Text -notmatch '--sandbox-delete-profile needs a name' -or $r.Text -match 'needs PowerShell') { throw "a refusal through the shim (exit $($r.Code)): $($r.Text)" }
    Write-Host 'shim: a colon and a parenthesis in what was typed reach the launcher, and its exit code comes back'

    # Started as a file by PowerShell itself, the same words, each quoted.
    Clear-Record
    $r = Start-Launcher $claude @('-p', '--mcp-config=https://x.example/m.json', '--add-dir=C:\some dir', '-x:y')
    if ($r.Code -ne 7) { throw "a launch with a dash and a colon in one word (exit $($r.Code)): $($r.Text)" }
    $rec = Get-Record
    if (($rec[-4..-1] -join '|') -cne 'arg -p|arg --mcp-config=https://x.example/m.json|arg --add-dir=C:\some dir|arg -x:y') { throw "started as a file, the end of the session's arguments: $($rec[-6..-1] -join ' | ')" }
    Write-Host 'launch: a word with a dash and a colon in it arrives whole'

    # And with the file's name in other letters than the file has, the
    # drive's among them (`c:\users\...`): Windows knows it for the same
    # file, and so must the launcher, or it takes PowerShell's split words
    # for its own.
    Clear-Record
    $r = Start-Launcher $claude.ToLowerInvariant() @('-p', '--add-dir=C:\some dir', '-x:y')
    if ($r.Code -ne 7) { throw "a launch by the file's name in small letters (exit $($r.Code)): $($r.Text)" }
    $rec = Get-Record
    if (($rec[-3..-1] -join '|') -cne 'arg -p|arg --add-dir=C:\some dir|arg -x:y') { throw "started as a file named in small letters, the end of the session's arguments: $($rec[-6..-1] -join ' | ')" }
    Write-Host 'launch: the same when the file is named in small letters'

    # The same, typed in a window that has asked for the old way of passing
    # arguments: the launcher runs in that session, and sets its own.
    Clear-Record
    $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "`$PSNativeCommandArgumentPassing = 'Legacy'; & '$claude' --sandbox-git; exit `$LASTEXITCODE")) '' $proj
    if ($r.Code -ne 7) { throw "a launch from a session set to Legacy (exit $($r.Code)): $($r.Text)" }
    Assert-Recorded "arg GIT_CONFIG_VALUE_0=$hostileName" 'the git name, from a Legacy session'
    Assert-Recorded "arg GIT_CONFIG_VALUE_1=$hostileMail" 'the git email, from a Legacy session'
    Assert-NotRecorded 'arg --privileged' 'the git name, from a Legacy session'
    Assert-Recorded "arg GIT_CONFIG_VALUE_2=$helper" 'the credential helper, from a Legacy session'
    Write-Host 'launch: and from a session set to the old way of passing arguments'

    # The installer itself, against the stand-ins, from such a session too: its
    # label template has quotes in it. Into a home of this script's own, and
    # told to leave the PATH alone besides.
    Clear-Record
    $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "`$PSNativeCommandArgumentPassing = 'Legacy'; & '$(Join-Path $repo 'install\claude.ps1')' -NoPathEdit; exit `$LASTEXITCODE"))
    if ($r.Code -ne 0 -or $r.Text -notmatch 'Done\.') { throw "an install against the stand-ins (exit $($r.Code)): $($r.Text)" }
    Assert-Recorded 'arg {{index .Config.Labels "sandbox.dockerfile_sha"}}' "the installer's label template"
    Assert-Recorded 'arg build' 'the build'
    $installed = Join-Path $env:SANDBOX_FAKE_HOME 'bin\claude-sandbox.ps1'
    if (-not (Test-Path -LiteralPath $installed) -or [IO.File]::ReadAllText($installed) -cne [IO.File]::ReadAllText($claude)) { throw 'the installed launcher is not the one this test wrote' }
    if (Test-Path -LiteralPath $env:SANDBOX_FAKE_USERPATH_FILE) { throw 'the installer wrote a PATH' }
    Write-Host 'install: goes through against the stand-ins, its arguments whole'

    # A launcher that PATH finds before the one the installer has just written:
    # an older one left where an earlier -Prefix put it. The name typed runs
    # that one, so the install and -Check say so. PATH is split at semicolons
    # here, and a .cmd is what cmd.exe runs.
    $oldBin = Join-Path $work 'oldbin'
    New-Item -ItemType Directory -Force -Path $oldBin | Out-Null
    [IO.File]::WriteAllText((Join-Path $oldBin 'claude-sandbox.cmd'), "@echo an older launcher`r`n")
    $installer = Join-Path $repo 'install\claude.ps1'
    $env:PATH = "$oldBin;$path"
    $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "& '$installer' -NoPathEdit; exit `$LASTEXITCODE"))
    $c = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "& '$installer' -Check; exit `$LASTEXITCODE"))
    $env:PATH = (Join-Path $env:SANDBOX_FAKE_HOME 'bin') + ";$oldBin;$path"
    $first = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "& '$installer' -NoPathEdit; exit `$LASTEXITCODE"))
    $env:PATH = $path
    if ($r.Code -ne 0 -or $r.Text -notmatch 'oldbin\\claude-sandbox\.cmd comes first on PATH, and is not the launcher this install wrote') {
        throw "an install with an older launcher ahead on PATH (exit $($r.Code)): $($r.Text)"
    }
    if ($c.Code -eq 0 -or $c.Text -notmatch 'launcher on PATH\s+.*oldbin\\claude-sandbox\.cmd comes first') { throw "-Check with an older launcher ahead on PATH (exit $($c.Code)): $($c.Text)" }
    if ($first.Code -ne 0 -or $first.Text -match 'comes first on PATH') { throw "an install whose own launcher PATH finds first (exit $($first.Code)): $($first.Text)" }
    Remove-Item -Recurse -Force -LiteralPath $oldBin
    Write-Host 'install: an older launcher that PATH finds first is said'

    # The shim replaced under a cmd.exe that is running it, which is what an
    # upgrade does: to the cmd.exe the upgrade was typed in, and to any that
    # has a session open. cmd.exe reads a batch file by position and opens it
    # again after each command, so it reads on in the new file from the byte
    # it had reached in the old one. v1.8.1's shim, installed here from the
    # release, had reached the end of its block; what this release has at
    # that byte must end the run. It had the middle of a comment there: a
    # command called "m" was run (a file of that name in the project, if
    # there was one), and the lines after it started the launcher again.
    $home181 = Join-Path $work 'home181'
    $swapProj = Join-Path $work 'swapproj'
    New-Item -ItemType Directory -Force -Path $swapProj | Out-Null
    $ranLetter = Join-Path $work 'letter-ran'
    foreach ($n in @('m', 'em', 'e', 'rem', 'exit')) {
        [IO.File]::WriteAllText((Join-Path $swapProj "$n.bat"), "@echo ran $n>>`"$ranLetter`"`r`n")
    }
    $env:SANDBOX_FAKE_HOME = $home181
    $env:SANDBOX_STATE_DIR = Join-Path $work 'state181'
    $env:SANDBOX_FAKE_USERPATH_FILE = Join-Path $work 'userpath181'
    try {
        foreach ($agent in @('claude', 'codex')) {
            $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -File ' + (Q (Join-Path $repo "tests\fixtures\v1.8.1\$agent.ps1")) + ' -NoPathEdit')
            if ($r.Code -ne 0) { throw "v1.8.1's $agent installer against the stand-ins (exit $($r.Code)): $($r.Text)" }
            $oldShim = Join-Path $home181 "bin\$agent-sandbox.cmd"
            $oldLauncher = Join-Path $home181 "bin\$agent-sandbox.ps1"
            $keptShim = Join-Path $work "$agent-v181.cmd"
            $keptLauncher = Join-Path $work "$agent-v181.ps1"
            Copy-Item -LiteralPath $oldShim -Destination $keptShim
            Copy-Item -LiteralPath $oldLauncher -Destination $keptLauncher
            $newShim = Join-Path $work "$agent-sandbox.cmd"
            $at = 392
            if ($agent -eq 'codex') { $at = 390 }
            $newBytes = [IO.File]::ReadAllBytes($newShim)
            if ([Text.Encoding]::ASCII.GetString($newBytes, $at, 21) -cne "exit /b %ERRORLEVEL%`n") { throw "this release's $agent shim does not have the line that ends a run at byte $at" }
            $env:PATH = (Split-Path -Parent $engine) + ';' + $path

            # A session open in cmd.exe through v1.8.1's shim while the upgrade is made.
            $env:FAKE_SWAP_FROM = $newShim
            $env:FAKE_SWAP_TO = $oldShim
            Clear-Record
            $r = Invoke-Child $cmdExe ('/d /c ' + (Q $oldShim) + ' -p hello') '' $swapProj
            Remove-Item Env:FAKE_SWAP_FROM, Env:FAKE_SWAP_TO
            if ([IO.File]::ReadAllText($oldShim) -cne [IO.File]::ReadAllText($newShim)) { throw "the $agent shim was not replaced while the session ran: the test proves nothing" }
            if ($r.Code -ne 7 -or (Get-RunCount) -ne 1 -or $r.Text -match 'is not recognized' -or (Test-Path -LiteralPath $ranLetter)) {
                throw "v1.8.1's $agent shim replaced by this release's under a session (exit $($r.Code), $(Get-RunCount) sessions): $($r.Text)"
            }

            # The same a release on: this release's shim, replaced under a
            # session by one with a longer version in it. It reads on from
            # the same byte, since pwsh is the line before it.
            $nextShim = Join-Path $work "$agent-next.cmd"
            $text = [IO.File]::ReadAllText($newShim)
            $longer = $text -replace '\(v[0-9][^)]*\)', '(v10.20.30-longer)'
            if ($longer -ceq $text) { throw "no version found in the $agent shim to make longer" }
            [IO.File]::WriteAllText($nextShim, $longer, $utf8)
            Copy-Item -LiteralPath (Join-Path $work "$agent-sandbox.ps1") -Destination $oldLauncher -Force
            $env:FAKE_SWAP_FROM = $nextShim
            $env:FAKE_SWAP_TO = $oldShim
            Clear-Record
            $r = Invoke-Child $cmdExe ('/d /c ' + (Q $oldShim) + ' -p hello') '' $swapProj
            Remove-Item Env:FAKE_SWAP_FROM, Env:FAKE_SWAP_TO
            if ([IO.File]::ReadAllText($oldShim) -cne $longer) { throw "the $agent shim was not replaced by the next one: the test proves nothing" }
            if ($r.Code -ne 7 -or (Get-RunCount) -ne 1 -or $r.Text -match 'is not recognized' -or (Test-Path -LiteralPath $ranLetter)) {
                throw "this release's $agent shim replaced by the next one under a session (exit $($r.Code), $(Get-RunCount) sessions): $($r.Text)"
            }

            # That this would show a shim that is laid out otherwise: the same
            # shim with four characters fewer above the line, put in under
            # v1.8.1's. cmd.exe then reads on in the middle of the line.
            $shifted = Join-Path $work "$agent-shifted.cmd"
            [IO.File]::WriteAllText($shifted, ($text -replace 'rem -----', 'rem -'), $utf8)
            Copy-Item -LiteralPath $keptShim -Destination $oldShim -Force
            Copy-Item -LiteralPath $keptLauncher -Destination $oldLauncher -Force
            $env:FAKE_SWAP_FROM = $shifted
            $env:FAKE_SWAP_TO = $oldShim
            Clear-Record
            $r = Invoke-Child $cmdExe ('/d /c ' + (Q $oldShim) + ' -p hello') '' $swapProj
            Remove-Item Env:FAKE_SWAP_FROM, Env:FAKE_SWAP_TO
            if ($r.Code -eq 7 -and (Get-RunCount) -eq 1 -and $r.Text -notmatch 'is not recognized' -and -not (Test-Path -LiteralPath $ranLetter)) {
                throw "a $agent shim with its last line four bytes early made no difference: this test cannot see the fault it is for"
            }
            if (Test-Path -LiteralPath $ranLetter) { Remove-Item -LiteralPath $ranLetter -Force }

            # And the upgrade itself, typed in cmd.exe through v1.8.1's shim.
            # v1.8.1's launcher fetches the installer from the network: the
            # one expression that does is given this tree's installer to read.
            Copy-Item -LiteralPath $keptShim -Destination $oldShim -Force
            $fetch = 'Invoke-RestMethod -Uri "$RawBase/install/$Agent.ps1"'
            $old181 = [IO.File]::ReadAllText($keptLauncher, $utf8)
            if (-not $old181.Contains($fetch)) { throw "v1.8.1's $agent launcher does not fetch its installer the way this test expects" }
            $installerHere = Join-Path $repo "install\$agent.ps1"
            [IO.File]::WriteAllText($oldLauncher, $old181.Replace($fetch, "Get-Content -Raw -LiteralPath '$installerHere'"), $utf8)
            $env:SANDBOX_FAKE_INSTALLER = $installerHere
            Clear-Record
            # With nothing after it, as it is typed: v1.8.1's launcher hands
            # an option on as the value of the installer's first parameter.
            $r = Invoke-Child $cmdExe ('/d /c ' + (Q $oldShim) + ' --sandbox-upgrade') '' $swapProj
            Remove-Item Env:SANDBOX_FAKE_INSTALLER
            # Not by its exit code: v1.8.1's launcher ends an upgrade with
            # whatever the last program answered, and the stand-in answers
            # the installer's own `docker run` (Codex's seeding) with 7.
            $began = ([regex]::Matches($r.Text, 'Installing the')).Count
            $ended = ([regex]::Matches($r.Text, 'Done\.')).Count
            if ($began -ne 1 -or $ended -ne 1 -or $r.Text -match 'is not recognized' -or $r.Text -match 'needs PowerShell' -or (Test-Path -LiteralPath $ranLetter)) {
                throw "an upgrade typed in cmd.exe through v1.8.1's $agent shim (exit $($r.Code), the installer began $began times): $($r.Text)"
            }
            if ([IO.File]::ReadAllText($oldShim) -cne [IO.File]::ReadAllText($newShim)) { throw "the upgrade did not leave this release's $agent shim ($((Get-Item -LiteralPath $oldShim).Length) bytes against $((Get-Item -LiteralPath $newShim).Length)): $($r.Text)" }
            $env:PATH = $path
        }
    } finally {
        $env:PATH = $path
        $env:SANDBOX_FAKE_HOME = Join-Path $work 'home'
        $env:SANDBOX_STATE_DIR = Join-Path $work 'state'
        $env:SANDBOX_FAKE_USERPATH_FILE = Join-Path $work 'userpath'
        foreach ($name in @('FAKE_SWAP_FROM', 'FAKE_SWAP_TO', 'SANDBOX_FAKE_INSTALLER')) { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
    }
    Write-Host 'shim: replaced under a cmd.exe that is running it, by this release and by the next, it ends that run and starts nothing'

    Clear-Record
    $r = Start-Launcher $claude @('--sandbox-doctor')
    if ($r.Code -ne 0) { throw "doctor (exit $($r.Code)): $($r.Text)" }
    Assert-Recorded 'arg {{index .Config.Labels "sandbox.installer_version"}}' 'the label template'
    Write-Host 'doctor: the label template reaches docker whole'

    $env:FAKE_DOWN = '1'
    $r = Start-Launcher $claude
    $doc = Start-Launcher $claude @('--sandbox-doctor')
    Remove-Item Env:FAKE_DOWN
    if ($r.Code -ne 1 -or $r.Text -notmatch 'cannot reach the docker daemon') { throw "a docker that is down was not reported (exit $($r.Code)): $($r.Text)" }
    if ($doc.Text -notmatch 'UNREACHABLE') { throw "doctor did not report a docker that is down: $($doc.Text)" }
    Write-Host 'launch: says when docker cannot be reached'

    # docker, git or gh as a batch file, ahead of the program on PATH. cmd.exe
    # runs a batch file and takes its arguments apart by rules of its own: with
    # this name in the project, a docker.cmd that hands its arguments on ran
    # the command in the middle. So one is refused, and not run.
    $batch = Join-Path $work 'batch'
    New-Item -ItemType Directory -Force -Path $batch | Out-Null
    $ranBatch = Join-Path $work 'batch-ran'
    $injected = Join-Path $work 'injected'
    Set-ProjectConfig $proj ("[user]`n`tname = $(ConvertTo-GitValue ('x" & echo injected>"' + $injected + '" & rem "'))`n")
    $path = $env:PATH
    foreach ($case in @(@('docker', 'cmd'), @('git', 'cmd'), @('gh', 'bat'))) {
        $name = $case[0]
        $file = Join-Path $batch "$name.$($case[1])"
        $rest = if ($name -eq 'docker') { "@`"$(Join-Path $bin 'docker.exe')`" %*" } else { '@exit /b 1' }
        [IO.File]::WriteAllText($file, "@echo ran>`"$ranBatch`"`r`n$rest`r`n")
        $env:PATH = "$batch;$path"
        Clear-Record
        $r = Start-Launcher $claude @('--sandbox-git')
        $doc = Start-Launcher $claude @('--sandbox-doctor')
        $ver = Start-Launcher $claude @('--sandbox-version')
        $env:SANDBOX_FAKE_HOME = Join-Path $work 'home2'
        $env:SANDBOX_STATE_DIR = Join-Path $work 'state2'
        $inst = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -File ' + (Q (Join-Path $repo 'install\claude.ps1')) + ' -NoPathEdit')
        $env:SANDBOX_FAKE_HOME = Join-Path $work 'home'
        $env:SANDBOX_STATE_DIR = Join-Path $work 'state'
        $env:PATH = $path
        Remove-Item -LiteralPath $file -Force
        if ((Test-Path -LiteralPath $ranBatch) -or (Test-Path -LiteralPath $injected)) { throw "$name as a batch file was run: $($r.Text) $($doc.Text) $($inst.Text)" }
        foreach ($x in @($r, $doc)) {
            if ($x.Code -ne 1 -or $x.Text -notmatch "$name on this machine is a batch file" -or $x.Text -notmatch "$name\.exe") { throw "$name as a batch file was not refused by the launcher (exit $($x.Code)): $($x.Text)" }
        }
        if ($ver.Code -ne 0 -or $ver.Text.Trim() -ne $want) { throw "the version was held up by a batch file (exit $($ver.Code)): $($ver.Text)" }
        if ($inst.Code -ne 78 -or $inst.Text -notmatch "$name on this machine is a batch file" -or $inst.Text -notmatch 'Nothing was installed') { throw "$name as a batch file was not refused by the installer (exit $($inst.Code)): $($inst.Text)" }
        if ((Test-Path -LiteralPath (Join-Path $work 'home2')) -or (Test-Path -LiteralPath (Join-Path $work 'state2'))) { throw "the installer wrote something beside a $name that is a batch file" }
        # The installer asks wsl what is there before it looks at the three.
        if (@(Get-Record | Where-Object { $_ -like '--- *' -and $_ -cne '--- wsl' }).Count -gt 0) { throw "docker or gh was run beside a $name that is a batch file:`n$((Get-Record) -join "`n")" }
    }
    # A docker that is an alias for a batch file is one too: the alias is
    # what the name finds, and the batch file is what would run.
    $aliased = Join-Path $batch 'aliased.cmd'
    [IO.File]::WriteAllText($aliased, "@echo ran>`"$ranBatch`"`r`n@`"$(Join-Path $bin 'docker.exe')`" %*`r`n")
    Clear-Record
    $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "Set-Alias -Name docker -Value '$aliased'; & '$claude' --sandbox-doctor; exit `$LASTEXITCODE")) '' $proj
    Remove-Item -LiteralPath $aliased -Force
    if ((Test-Path -LiteralPath $ranBatch) -or $r.Code -ne 1 -or $r.Text -notmatch 'docker on this machine is a batch file') { throw "docker as an alias for a batch file (exit $($r.Code)): $($r.Text)" }
    # And -Check, on the install made above, says so for each, and does not
    # go on to ask a docker that is one.
    $file = Join-Path $batch 'docker.cmd'
    [IO.File]::WriteAllText($file, "@echo ran>`"$ranBatch`"`r`n@`"$(Join-Path $bin 'docker.exe')`" %*`r`n")
    $env:PATH = "$batch;$path"
    Clear-Record
    $c = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -File ' + (Q (Join-Path $repo 'install\claude.ps1')) + ' -Check')
    $env:PATH = $path
    Remove-Item -LiteralPath $file -Force
    if ($c.Code -eq 0 -or $c.Text -notmatch 'docker\s+a batch file \(.*docker\.cmd\): the launcher refuses one' -or $c.Text -notmatch 'launcher\s+current') {
        throw "-Check beside a docker that is a batch file (exit $($c.Code)): $($c.Text)"
    }
    if (Test-Path -LiteralPath $ranBatch) { throw "-Check ran a docker that is a batch file: $($c.Text)" }
    Write-Host 'batch files: docker, git or gh as one is refused, and not run'

    # A credential helper the project names, and none of the user's own to
    # answer before it. It must not run: not for a launch, not for doctor.
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, '')
    Set-ProjectConfig $proj "[credential]`n`thelper = $(ConvertTo-GitValue $planted)`n"
    Clear-Record
    $r = Start-Launcher $claude @('--sandbox-git')
    $doc = Start-Launcher $claude @('--sandbox-doctor')
    if (Test-Path -LiteralPath $marker) { throw "the helper the project names was run: $($r.Text) $($doc.Text)" }
    if ($r.Code -ne 7 -or $r.Text -notmatch 'no credential stored for example\.invalid') { throw "a launch with a planted helper (exit $($r.Code)): $($r.Text)" }
    if ($r.Text -notmatch 'the credential\.helper this repository sets is not used for example\.invalid' -or $doc.Text -notmatch 'the credential\.helper this repository sets is not used') {
        throw "nothing said that the repository's helper was passed over: $($r.Text) $($doc.Text)"
    }
    if (@(Get-Record | Where-Object { $_ -like '*SANDBOX_GIT_TOKEN*' }).Count -gt 0) { throw 'a credential was forwarded' }
    # That it would have run, had git been asked in the project: without this,
    # the check above passes for a helper that could never run.
    $env:SANDBOX_FAKE_SYSTEM_DIR = $proj
    $r = Start-Launcher $claude @('--sandbox-git')
    Remove-Item Env:SANDBOX_FAKE_SYSTEM_DIR
    if (-not (Test-Path -LiteralPath $marker)) { throw "the planted helper does not run even where it should: $($r.Text)" }
    Remove-Item -LiteralPath $marker -Force
    # And asked from a directory two below a repository that names a helper,
    # git looks for no repository above it: C:\ is above the system's directory.
    $below = Join-Path $proj 'one\two'
    New-Item -ItemType Directory -Force -Path $below | Out-Null
    $env:SANDBOX_FAKE_SYSTEM_DIR = $below.ToUpperInvariant()
    $r = Start-Launcher $claude @('--sandbox-git')
    Remove-Item Env:SANDBOX_FAKE_SYSTEM_DIR
    if (Test-Path -LiteralPath $marker) { throw "git looked above the directory it was asked from: $($r.Text)" }
    Write-Host 'git credential: a helper the project names is not run, nor one above where git is asked'

    # The project as the root of a drive, where git was once asked: a drive
    # letter of this script's own, for as long as this takes.
    $free = @('Z', 'Y', 'X', 'W', 'V', 'U', 'T', 'S', 'R', 'Q') | Where-Object { [IO.Directory]::GetLogicalDrives() -notcontains "${_}:\" } | Select-Object -First 1
    $rootDir = Join-Path $work 'drive'
    New-Item -ItemType Directory -Force -Path $rootDir | Out-Null
    $subst = Join-Path $env:SystemRoot 'System32\subst.exe'
    $r = if ($free) { Invoke-Child $subst "${free}: $(Q $rootDir)" } else { @{ Code = 1; Text = 'no drive letter is free' } }
    if ($r.Code -ne 0) {
        if (-not $env:SANDBOX_WINTEST_NO_DRIVE) { throw "could not make a drive to be a project's root: $($r.Text)" }
        Write-Host "note: no drive could be made ($($r.Text.Trim())); a project at a drive's root was not tried"
    } else {
        $drive = "${free}:"
        $r = Invoke-Child 'git.exe' 'init -q .' '' "$drive\"
        if ($r.Code -ne 0) { throw "git init at ${drive}\: $($r.Text)" }
        Set-ProjectConfig "$drive\" "[credential]`n`thelper = $(ConvertTo-GitValue $planted)`n"
        $r = Start-Launcher $claude @('--sandbox-git') "$drive\"
        $doc = Start-Launcher $claude @('--sandbox-doctor') "$drive\"
        if (Test-Path -LiteralPath $marker) { throw "at a drive's root, the helper the project names was run: $($r.Text) $($doc.Text)" }
        if ($r.Code -ne 7 -or $r.Text -notmatch 'no credential stored for example\.invalid') { throw "a launch at a drive's root (exit $($r.Code)): $($r.Text)" }
        Write-Host "git credential: nor is it for a project that is the root of a drive ($drive)"
    }

    # The project on a network share. PowerShell's name for such a directory
    # is not the file system's (Microsoft.PowerShell.Core\FileSystem::\\server\...),
    # and docker was handed PowerShell's. This machine's own drive, as the
    # share Windows makes of it, stands in for one where the account may use it.
    $uncProj = '\\localhost\' + $work.Substring(0, 1) + '$' + $work.Substring(2) + '\uncproj'
    New-Item -ItemType Directory -Force -Path (Join-Path $work 'uncproj') | Out-Null
    if ($work -notmatch '^[A-Za-z]:\\' -or -not (Test-Path -LiteralPath $uncProj)) {
        Write-Host "note: this account cannot reach its drive as a share ($uncProj); a project on a share was not tried"
    } else {
        Clear-Record
        $r = Invoke-Child $engine ('-NoProfile -ExecutionPolicy Bypass -Command ' + (Q "Set-Location -LiteralPath '$uncProj'; & '$claude'; exit `$LASTEXITCODE"))
        if ($r.Code -ne 7 -or $r.Text -match 'cannot mirror') { throw "a launch from a share (exit $($r.Code)): $($r.Text)" }
        $rec = Get-Record
        $mount = @($rec | Where-Object { $_ -like 'arg *uncproj:*' })
        if ($mount.Count -ne 1 -or $mount[0] -notmatch '^arg \\\\localhost\\[A-Za-z]\$\\.*\\uncproj:/mnt/unc/localhost/[A-Za-z]\$/.*/uncproj$' -or
            @($rec | Where-Object { $_ -like '*FileSystem::*' }).Count -gt 0) {
            throw "from a share, the project's mount was: $($mount -join ' | ')"
        }
        Write-Host 'launch: from a network share, docker is handed the share''s own path'
    }

    # A link in the project given to --sandbox-rw or --sandbox-ro. docker mounts
    # what a link names, and the launcher judged the link's own name: one that
    # a session had left to a directory under the home passed every refusal.
    # Junctions here, which any account may make.
    $sshDir = Join-Path $env:SANDBOX_FAKE_HOME '.ssh'
    $dataDir = Join-Path $work 'linked data'
    New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
    New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
    $junctions = @((Join-Path $proj 'notes'), (Join-Path $proj 'shared'))
    $cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
    try {
        $r = Invoke-Child $cmdExe ('/d /c mklink /J ' + (Q $junctions[0]) + ' ' + (Q $sshDir))
        if ($r.Code -ne 0) { throw "mklink /J: $($r.Text)" }
        $r = Invoke-Child $cmdExe ('/d /c mklink /J ' + (Q $junctions[1]) + ' ' + (Q $dataDir))
        if ($r.Code -ne 0) { throw "mklink /J: $($r.Text)" }
        Clear-Record
        $r = Start-Launcher $claude @('--sandbox-rw', '.\notes')
        if ($r.Code -ne 1 -or $r.Text -notmatch '\.ssh is where your host keeps what it runs at login') {
            throw "a junction to a directory under the home, given to --sandbox-rw (exit $($r.Code)): $($r.Text)"
        }
        if (@(Get-Record | Where-Object { $_ -like 'arg *notes*' -or $_ -ceq 'arg run' }).Count -gt 0) {
            throw "a session was started with it:`n$((Get-Record) -join "`n")"
        }
        Clear-Record
        $r = Start-Launcher $claude @('--sandbox-ro', '.\shared')
        if ($r.Code -ne 7) { throw "a junction to a directory that may be mounted (exit $($r.Code)): $($r.Text)" }
        $rec = Get-Record
        if (@($rec | Where-Object { $_ -match '^arg .*\\linked data:/mnt/[a-z]/.*/linked data:ro$' }).Count -ne 1 -or
            @($rec | Where-Object { $_ -like 'arg *\shared:*' }).Count -gt 0) {
            throw "through a junction, the mount was: $(@($rec | Where-Object { $_ -like 'arg *:ro' }) -join ' | ')"
        }
        Write-Host 'launch: a junction given to --sandbox-rw or --sandbox-ro is judged and mounted as the directory it names'
    } finally {
        # The junction itself, and not what it names.
        foreach ($j in $junctions) { if (Test-Path -LiteralPath $j) { [IO.Directory]::Delete($j) } }
    }

    # A link made inside a Linux container. `ln -s` there, on a Windows drive,
    # leaves a file with a mark of its own kind that only Linux follows. .NET
    # gives it no target, so it was taken for a file of its own name, and
    # docker, whose side is Linux, mounted what it points at: the link a
    # session can make. Made here as Linux makes it, by writing the mark.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class TestReparse {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle handle, uint code, byte[] input, int inputLength, IntPtr output, int outputLength, out int returned, IntPtr overlapped);
    // Make the file at this path a reparse point with this tag and data.
    // 0, or the error Windows gave.
    public static int Set(string path, uint tag, byte[] data) {
        using (SafeFileHandle h = CreateFileW(path, 0x40000000, 7, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero)) {
            if (h.IsInvalid) return Marshal.GetLastWin32Error();
            byte[] buffer = new byte[8 + data.Length];
            BitConverter.GetBytes(tag).CopyTo(buffer, 0);
            BitConverter.GetBytes((ushort)data.Length).CopyTo(buffer, 4);
            data.CopyTo(buffer, 8);
            int returned;
            if (!DeviceIoControl(h, 0x000900A4, buffer, buffer.Length, IntPtr.Zero, 0, out returned, IntPtr.Zero)) return Marshal.GetLastWin32Error();
            return 0;
        }
    }
}
'@
    function New-LinuxLink([string]$Path, [string]$Target) {
        [IO.File]::WriteAllBytes($Path, (New-Object byte[] 0))
        # The tag of a link made by Linux, and its data: a version, then the target.
        [byte[]]$data = @(2, 0, 0, 0) + [Text.Encoding]::UTF8.GetBytes($Target)
        return [TestReparse]::Set($Path, [uint32]2684354589, $data)
    }
    $lxDir = Join-Path $proj 'lxnotes'
    $lxFile = Join-Path $proj 'lxout.log'
    $plainMark = Join-Path $proj 'marked.dat'
    [IO.File]::WriteAllText((Join-Path $dataDir 'x.txt'), 'data')
    try {
        $made = New-LinuxLink $lxDir '../home/.ssh'
        if ($made -eq 0) { $made = New-LinuxLink $lxFile '../linked data/x.txt' }
        if ($made -ne 0) {
            Write-Host "note: a link as Linux makes them could not be made here (error $made); it was not tried"
        } else {
            # The check on the check: it is the kind of thing that passed.
            $seen = Get-Item -LiteralPath $lxDir -Force
            if (-not ($seen.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $null -ne $seen.LinkTarget) {
                throw "what was made is not a link without a target: $($seen.Attributes), '$($seen.LinkTarget)'"
            }
            foreach ($case in @(@('--sandbox-rw', '.\lxnotes'), @('--sandbox-ro', '.\lxout.log'), @('--sandbox-ro', '.\lxnotes\known_hosts'))) {
                Clear-Record
                $r = Start-Launcher $claude $case
                if ($r.Code -ne 1 -or $r.Text -notmatch 'is a link that Windows cannot follow' -or $r.Text -notmatch 'Name what it points at instead') {
                    throw "a link made as Linux makes them, given as $($case -join ' ') (exit $($r.Code)): $($r.Text)"
                }
                if (@(Get-Record | Where-Object { $_ -ceq 'arg run' }).Count -gt 0) { throw "a session was started with it:`n$((Get-Record) -join "`n")" }
            }
            $r = Start-Launcher $claude @('--sandbox-ro', '.\lxout.log', '--sandbox-doctor')
            if ($r.Text -notmatch 'read-only mount\s+\.\\lxout\.log REFUSED .* is a link that Windows cannot follow') { throw "doctor on such a link: $($r.Text)" }
            Write-Host 'launch: a link made inside a Linux container is refused, by itself and on the way to something'
        }

        # Not every such mark is a link. A file that is only marked, as one that
        # OneDrive has not fetched is, names nothing else and is the file itself:
        # it is mounted as before. The mark of a socket file here, which says
        # nothing of another place either.
        [IO.File]::WriteAllText($plainMark, 'data')
        $made = [TestReparse]::Set($plainMark, [uint32]2147483683, (New-Object byte[] 0))
        if ($made -ne 0) {
            Write-Host "note: a file with a mark that names no other place could not be made here (error $made); it was not tried"
        } else {
            Clear-Record
            $r = Start-Launcher $claude @('--sandbox-ro', '.\marked.dat')
            if ($r.Code -ne 7 -or @(Get-Record | Where-Object { $_ -match '^arg .*\\marked\.dat:/mnt/[a-z]/.*/marked\.dat:ro$' }).Count -ne 1) {
                throw "a file with a mark that is no link's (exit $($r.Code)): $($r.Text)`n$((Get-Record) -join "`n")"
            }
            Write-Host 'launch: a file that is marked and is no link is mounted as it was'
        }
    } finally {
        foreach ($f in @($lxDir, $lxFile, $plainMark)) { try { [IO.File]::Delete($f) } catch { } }
    }

    # A volume mounted in a folder. What such a folder points at is the volume
    # and no path, so there is nowhere to follow it to: the folder's own path
    # is the one to mount, and it was "does not exist". A junction to this
    # drive's own volume stands in for one, which any account may make.
    $volume = ''
    $r = Invoke-Child (Join-Path $env:SystemRoot 'System32\mountvol.exe') ((Q ($work.Substring(0, 2) + '\')) + ' /L')
    if ($r.Text -match '(\\\\\?\\Volume\{[0-9A-Fa-f-]+\}\\)') { $volume = $Matches[1] }
    $asVolume = Join-Path $proj 'asvolume'
    if (-not $volume) {
        Write-Host "note: this drive's volume has no name to make a junction to; a volume mounted in a folder was not tried"
    } else {
        try {
            $r = Invoke-Child $cmdExe ('/d /c mklink /J ' + (Q $asVolume) + ' ' + (Q $volume))
            if ($r.Code -ne 0) { throw "mklink /J to a volume: $($r.Text)" }
            $through = $asVolume + $dataDir.Substring(2)
            if (-not (Test-Path -LiteralPath $through)) { throw "the junction to the volume does not lead to $dataDir" }
            Clear-Record
            $r = Start-Launcher $claude @('--sandbox-ro', $through)
            $rec = Get-Record
            if ($r.Code -ne 7 -or @($rec | Where-Object { $_ -match '^arg .*\\asvolume\\.*\\linked data:/mnt/[a-z]/.*/asvolume/.*/linked data:ro$' }).Count -ne 1) {
                throw "a path through a folder that is a volume (exit $($r.Code)): $($r.Text)`n$(@($rec | Where-Object { $_ -like 'arg *:ro' }) -join ' | ')"
            }
            Write-Host 'launch: a folder that is a mounted volume is mounted by its own path'
        } finally {
            if (Test-Path -LiteralPath $asVolume) { [IO.Directory]::Delete($asVolume) }
        }
    }

    # A project entered through a junction, and a path inside it given to
    # --sandbox-ro. The project is mounted under the name it was entered by;
    # the path has its links followed. Mounted under its own name, the
    # directory pinned was one the session never looks in, and the project's
    # stayed writable.
    $realProj = Join-Path $work 'realproj'
    $junction = Join-Path $work 'jproj'
    New-Item -ItemType Directory -Force -Path (Join-Path $realProj 'sub'), (Join-Path $realProj 'out') | Out-Null
    $r = Invoke-Child $cmdExe ('/d /c mklink /J ' + (Q $junction) + ' ' + (Q $realProj))
    if ($r.Code -ne 0) { throw "mklink /J for a project: $($r.Text)" }
    try {
        $asContainer = { param([string]$p) '/mnt/' + $p.Substring(0, 1).ToLower() + ($p.Substring(2) -replace '\\', '/') }
        Clear-Record
        $r = Start-Launcher $claude @('--sandbox-ro', '.\sub', '--sandbox-rw', '.\out') $junction
        $rec = Get-Record
        $wantProject = "arg ${junction}:$(& $asContainer $junction)"
        $wantRo = "arg $(Join-Path $realProj 'sub'):$(& $asContainer $junction)/sub:ro"
        $wantRw = "arg $(Join-Path $realProj 'out'):$(& $asContainer $junction)/out"
        foreach ($want in @($wantProject, $wantRo, $wantRw)) {
            if (@($rec | Where-Object { $_ -ieq $want }).Count -ne 1) {
                throw "from a project entered through a junction (exit $($r.Code)), no '$want' in: $(@($rec | Where-Object { $_ -like 'arg *:/mnt/*' }) -join ' | ')`n$($r.Text)"
            }
        }
        if ($r.Code -ne 7) { throw "a launch from a project entered through a junction (exit $($r.Code)): $($r.Text)" }
        Write-Host 'launch: a path inside a project entered through a junction is pinned where the project is'
    } finally {
        if (Test-Path -LiteralPath $junction) { [IO.Directory]::Delete($junction) }
    }

    # A credential helper kept under a directory with an accented letter, and a
    # name with one, on a console that is not set to UTF-8. git writes UTF-8
    # whatever the console is set to. And the console is left as it was.
    $e = [string][char]0xE9
    $accented = Join-Path $work "h${e}lpers"
    New-Item -ItemType Directory -Force -Path $accented | Out-Null
    [IO.File]::WriteAllText((Join-Path $accented 'cred'), "#!/bin/sh`necho username=ada`necho password=accented`n")
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[user]`n`tname = Jos$e`n[credential]`n`thelper = `"$((Join-Path $accented 'cred').Replace('\', '/'))`"`n", $utf8)
    Set-ProjectConfig $proj ''
    try { $console = [Console]::OutputEncoding; [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(437) }
    catch { $console = $null; Write-Host 'note: there is no console here to set to another encoding' }
    Clear-Record
    $r = Start-Launcher $claude @('--sandbox-git')
    if ($r.Code -ne 7) { throw "a launch with an accented helper (exit $($r.Code)): $($r.Text)" }
    Assert-Recorded "arg GIT_CONFIG_VALUE_0=Jos$e" 'a name with an accent'
    Assert-Recorded 'env SANDBOX_GIT_TOKEN=accented' 'a helper under a directory with an accent'
    if ($console -and [Console]::OutputEncoding.CodePage -ne 437) { throw "the console was left set to code page $([Console]::OutputEncoding.CodePage)" }
    Write-Host 'git: read as UTF-8, and the console is as it was'

    # Two accounts, one of them for the project's directory, as someone with a
    # work and a private login has: the one for this directory answers, and the
    # environment is as it was afterwards.
    # The directory as git names it, which is how it compares it.
    $slashes = (Invoke-Child 'git.exe' 'rev-parse --show-toplevel' '' $proj).Text.Trim()
    [IO.File]::WriteAllText((Join-Path $work 'here.inc'), "[credential]`n`thelper =`n`thelper = `"!f(){ echo username=ada; echo password=here; }; f`"`n")
    [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[credential]`n`thelper = `"!f(){ echo username=ada; echo password=everywhere; }; f`"`n[includeIf `"gitdir/i:$slashes/`"]`n`tpath = here.inc`n")
    Set-ProjectConfig $proj "[credential]`n`thelper = $(ConvertTo-GitValue $planted)`n"
    $tree = Get-Tree ([IO.File]::ReadAllText($claude, [Text.Encoding]::UTF8))
    foreach ($name in @('Invoke-Git', 'Set-ProcessVariable', 'Get-GitUrlHost', 'Get-GitUrlUser', 'Get-GitCredentialSettings', 'Get-GitCredentialView', 'Get-GitVersionText', 'Get-GitAskDir', 'Get-GitCredential')) {
        . ([scriptblock]::Create((Get-FunctionText $tree $name)))
    }
    Set-Location $proj
    $before = (Get-ChildItem Env: | Where-Object { $_.Name -like 'GIT_*' } | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '|'
    $got = @(Get-GitCredential 'example.invalid')
    $after = (Get-ChildItem Env: | Where-Object { $_.Name -like 'GIT_*' } | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '|'
    if ($got.Count -ne 2 -or $got[1] -ne 'here') { throw "the credential for this directory did not come: '$($got -join ' ')'" }
    if ($before -ne $after) { throw "the environment was not put back: $after" }
    if (Test-Path -LiteralPath $marker) { throw 'the helper the project names was run' }
    Write-Host 'git credential by directory: ok'
} finally {
    if ($console) { [Console]::OutputEncoding = $console }
    Set-Location $repo
    if ($drive) { & (Join-Path $env:SystemRoot 'System32\subst.exe') $drive /d | Out-Null }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
exit 0
