param(
    [string]$RuntimeDir,
    [int]$Difficulty = -1,
    [int]$TimeoutSec = 180,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

function Resolve-Runtime {
    param([string]$Override)
    if (-not [string]::IsNullOrWhiteSpace($Override)) { return $Override.Trim() }
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'BF1BotAI\BF1BotLauncher.exe')) {
        return $PSScriptRoot
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        return (Join-Path $env:LOCALAPPDATA 'BF1Emperor')
    }
    return (Join-Path $env:USERPROFILE 'AppData\Local\BF1Emperor')
}

$rt = Resolve-Runtime -Override $RuntimeDir
$aiRoot = Join-Path $rt 'BF1BotAI'
$launcherExe = Join-Path $aiRoot 'BF1BotLauncher.exe'
$backupsDir = Join-Path $aiRoot 'backups'
$logPath = Join-Path $rt 'ai_inject.log'
$diffPath = Join-Path $rt 'ai_difficulty.txt'

$effDiff = 4
if ($Difficulty -ge 0 -and $Difficulty -le 4) {
    $effDiff = $Difficulty
} elseif (Test-Path -LiteralPath $diffPath) {
    $raw = (Get-Content -LiteralPath $diffPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue).Trim()
    $parsed = 0
    if ([int]::TryParse($raw, [ref]$parsed) -and $parsed -ge 0 -and $parsed -le 4) {
        $effDiff = $parsed
    }
}

$phase1Flags = '0x3F'
$phase2Flags = '0x7FFF'
$vehicleFlags = '0x7CF'

if ($DryRun) {
    Write-Host "DRYRUN OK: launcher=$launcherExe difficulty=$effDiff phase1=$phase1Flags phase2=$phase2Flags veh=$vehicleFlags"
    exit 0
}

function Write-InjectLog {
    param([string]$Msg)
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] $Msg"
    try {
        if (-not (Test-Path -LiteralPath $rt)) { New-Item -ItemType Directory -Path $rt -Force | Out-Null }
        [System.IO.File]::AppendAllText($logPath, $line + "`r`n", [System.Text.UTF8Encoding]::new($false))
    } catch {}
}

if (-not (Test-Path -LiteralPath $launcherExe)) {
    Write-InjectLog "ERROR: Missing $launcherExe"
    exit 1
}

try { [System.IO.File]::WriteAllText($logPath, '', [System.Text.UTF8Encoding]::new($false)) } catch {}
Write-InjectLog "Headless injector started (difficulty=$effDiff)"

function Invoke-AiModule {
    param(
        [string]$ModuleName,
        [string[]]$ModArgs,
        [int]$ExecTimeoutSec = 45
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $launcherExe
    $psi.WorkingDirectory = $aiRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $allArgs = @('--run-module', $ModuleName) + $ModArgs
    $escaped = $allArgs | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }
    $psi.Arguments = ($escaped -join ' ')

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($ExecTimeoutSec * 1000)) {
        try { $p.Kill() } catch {}
        return @{ Code = 124; Output = "timeout after ${ExecTimeoutSec}s" }
    }
    [void]$p.WaitForExit()
    $combined = (($outTask.GetAwaiter().GetResult() + "`n" + $errTask.GetAwaiter().GetResult())).Trim()
    return @{ Code = $p.ExitCode; Output = $combined }
}

function Test-Bf1ProcessReady {
    param([System.Diagnostics.Process]$Proc)
    try {
        if ($Proc.HasExited) { return $false }
        if ($Proc.MainWindowHandle -eq [IntPtr]::Zero) { return $false }
        $title = [string]$Proc.MainWindowTitle
        if ($title -notmatch 'battlefield') { return $false }
        foreach ($m in $Proc.Modules) {
            if ($m.ModuleName -ieq 'bf1bot.dll') { return $true }
        }
    } catch {}
    return $false
}

function Wait-ReadyBf1Pid {
    param([int]$MaxWaitSec = 180)
    $deadline = (Get-Date).AddSeconds($MaxWaitSec)
    $candPid = 0
    $candSince = $null
    while ((Get-Date) -lt $deadline) {
        $procs = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
        $readyNow = 0
        for ($i = $procs.Count - 1; $i -ge 0; $i--) {
            if (Test-Bf1ProcessReady -Proc $procs[$i]) {
                $readyNow = $procs[$i].Id
                break
            }
        }
        if ($readyNow -gt 0) {
            if ($candPid -ne $readyNow) {
                $candPid = $readyNow
                $candSince = Get-Date
                Write-InjectLog "Detected BF1 window + bf1bot.dll (PID=$readyNow), holding 2.0s..."
            } elseif ($candSince -and ((Get-Date) - $candSince).TotalSeconds -ge 2.0) {
                return $readyNow
            }
        } else {
            $candPid = 0
            $candSince = $null
        }
        Start-Sleep -Milliseconds 500
    }
    return 0
}

function Invoke-FullInjection {
    param([int]$TargetPid, [int]$DiffLevel)
    Write-InjectLog "Starting 30-hook injection into PID=$TargetPid, difficulty=$DiffLevel"

    foreach ($mod in @('base_patches', 'targeting_p2_patches', 'nav_patches', 'medic_safe_revive', 'nav_door_fix')) {
        $res = Invoke-AiModule -ModuleName 'bf1_loader' -ModArgs @('--pid', "$TargetPid", 'apply', $mod)
        $low = $res.Output.ToLowerInvariant()
        if ($res.Code -eq 0 -or $low.Contains('already') -or $low.Contains('installed')) {
            Write-InjectLog "  [Layer2] ${mod}: OK"
        } else {
            $last = ($res.Output -split "`r?`n")[-1]
            Write-InjectLog "  [Layer2] ${mod}: rc=$($res.Code) $last"
            if ($low -match 'not found in pid|is not running|not a running|winerror=299|access is denied') {
                return @{ Ok = $false; Err = $res.Output }
            }
        }
    }

    foreach ($pname in @('revive-allow-offroute-nav', 'revive-allow-offroute-q', 'door-open-skip', 'conquest-spawn-ally-weight-4', 'conquest-spawn-ally-cap-60')) {
        $res = Invoke-AiModule -ModuleName 'patch_tool' -ModArgs @('apply', $pname, '--pid', "$TargetPid")
        $low = $res.Output.ToLowerInvariant()
        if ($res.Code -eq 0 -or $low.Contains('already') -or $low.Contains('match')) {
            Write-InjectLog "  [Micro] ${pname}: OK"
        } else {
            $last = ($res.Output -split "`r?`n")[-1]
            Write-InjectLog "  [Micro] ${pname}: rc=$($res.Code) $last"
        }
    }

    $brainState = Join-Path $backupsDir "brain_state_$TargetPid.json"
    if (-not (Test-Path -LiteralPath $brainState)) {
        $res = Invoke-AiModule -ModuleName 'brain_loader' -ModArgs @('--pid', "$TargetPid", 'inject')
        if ($res.Code -ne 0) {
            Write-InjectLog "  [Infantry] inject FAILED rc=$($res.Code): $($res.Output)"
            return @{ Ok = $false; Err = $res.Output }
        }
        Write-InjectLog '  [Infantry] inject (14 hooks): OK'
    } else {
        Write-InjectLog '  [Infantry] already injected, refreshing flags'
    }

    foreach ($cmdArgs in @(
        @('enable', '1'),
        @('combat-enable', '1'),
        @('difficulty', "$DiffLevel"),
        @('phase1-flags', $phase1Flags),
        @('phase2-flags', $phase2Flags),
        @('perf-mode', 'on')
    )) {
        $res = Invoke-AiModule -ModuleName 'brain_loader' -ModArgs (@('--pid', "$TargetPid") + $cmdArgs)
        Write-InjectLog "  [Infantry] $($cmdArgs -join ' '): rc=$($res.Code)"
    }

    $vehState = Join-Path $backupsDir "vehicle_state_$TargetPid.json"
    $vehOk = $false
    if (-not (Test-Path -LiteralPath $vehState)) {
        $res = Invoke-AiModule -ModuleName 'vehicle_loader' -ModArgs @('inject', '--pid', "$TargetPid", '--enable', '--flags', $vehicleFlags)
        $last = ($res.Output -split "`r?`n")[-1]
        Write-InjectLog "  [Vehicle] inject (16 hooks, flags=$vehicleFlags): rc=$($res.Code) $last"
        $vehOk = ($res.Code -eq 0)
    } else {
        $r1 = Invoke-AiModule -ModuleName 'vehicle_loader' -ModArgs @('enable', '--pid', "$TargetPid", '1')
        $r2 = Invoke-AiModule -ModuleName 'vehicle_loader' -ModArgs @('flags', '--pid', "$TargetPid", $vehicleFlags)
        $vehOk = ($r1.Code -eq 0 -and $r2.Code -eq 0)
        Write-InjectLog "  [Vehicle] refresh flags=${vehicleFlags}: ok=$vehOk"
    }

    if ($vehOk) {
        $rtm = Invoke-AiModule -ModuleName 'vehicle_loader' -ModArgs @('tank-mode', '--pid', "$TargetPid", '0')
        Write-InjectLog "  [Vehicle] tank-mode 0: rc=$($rtm.Code)"
    }

    [void](Invoke-AiModule -ModuleName 'bot_identity' -ModArgs @('--pid', "$TargetPid", 'apply-if-needed') -ExecTimeoutSec 15)

    $bStat = Invoke-AiModule -ModuleName 'brain_loader' -ModArgs @('--pid', "$TargetPid", 'status') -ExecTimeoutSec 10
    $vStat = Invoke-AiModule -ModuleName 'vehicle_loader' -ModArgs @('status', '--pid', "$TargetPid") -ExecTimeoutSec 10
    Write-InjectLog ('  [Status/Infantry] ' + (($bStat.Output -split "`r?`n")[0]))
    Write-InjectLog ('  [Status/Vehicle] ' + (($vStat.Output -split "`r?`n")[0]))
    return @{ Ok = $true; Err = '' }
}

$targetPid = Wait-ReadyBf1Pid -MaxWaitSec $TimeoutSec
if ($targetPid -le 0) {
    Write-InjectLog 'ERROR: Timed out waiting for Battlefield window + bf1bot.dll'
    exit 2
}

for ($attempt = 1; $attempt -le 3; $attempt++) {
    $res = Invoke-FullInjection -TargetPid $targetPid -DiffLevel $effDiff
    if ($res.Ok) {
        Write-InjectLog 'ALL 30 HOOKS INJECTED SUCCESSFULLY.'
        exit 0
    }
    $snip = if ($res.Err) { $res.Err.Substring(0, [Math]::Min(120, $res.Err.Length)) } else { 'unknown' }
    Write-InjectLog "Attempt $attempt failed ($snip), re-waiting..."
    Start-Sleep -Seconds 2
    $targetPid = Wait-ReadyBf1Pid -MaxWaitSec 60
    if ($targetPid -le 0) { break }
}

Write-InjectLog 'ERROR: Injection failed after retries.'
exit 3
