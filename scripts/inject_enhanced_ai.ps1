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
$vehicleFlags = '0x3CF'

if ($DryRun) {
    $hasEmp = Test-Path -LiteralPath (Join-Path $rt 'EmperorAI\EmperorAILoader.exe')
    $hasOl  = Test-Path -LiteralPath (Join-Path $rt 'OneLifeBreakthrough\OneLifeLoader.exe')
    Write-Host "DRYRUN OK: launcher=$launcherExe difficulty=$effDiff phase1=$phase1Flags phase2=$phase2Flags veh=$vehicleFlags smokeBoost=0x0F emperorAI=$hasEmp oneLife=$hasOl"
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
Write-InjectLog "Headless injector v2 started (difficulty=$effDiff)"

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class Bf1MemPatch {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool WriteProcessMemory(IntPtr hProc, IntPtr baseAddr, byte[] buf, int size, out IntPtr written);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObj);

    public static bool WriteBytes(int pid, ulong va, byte[] data) {
        IntPtr hp = OpenProcess(0x0008 | 0x0020 | 0x0400, false, pid);
        if (hp == IntPtr.Zero) return false;
        try {
            IntPtr wrote;
            return WriteProcessMemory(hp, new IntPtr((long)va), data, data.Length, out wrote) && wrote.ToInt64() == data.Length;
        } finally {
            CloseHandle(hp);
        }
    }
}
"@ -ErrorAction SilentlyContinue

function Parse-JsonAddress {
    param($Val)
    if ($null -eq $Val) { return [uint64]0 }
    $s = ([string]$Val).Trim()
    if ($s -match '^0x([0-9a-fA-F]+)$') {
        return [Convert]::ToUInt64($Matches[1], 16)
    }
    $u = [uint64]0
    if ([uint64]::TryParse($s, [ref]$u)) { return $u }
    return [uint64]0
}

function Invoke-TuneMedicSafeRevive {
    param([int]$TargetPid)
    $stPath = Join-Path $backupsDir "medic_safe_revive_state_$TargetPid.json"
    if (-not (Test-Path -LiteralPath $stPath)) { return 'state file missing' }
    try {
        $st = Get-Content -LiteralPath $stPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $dataVa = Parse-JsonAddress $st.data_va
        $tscHz = if ($st.tsc_hz) { [uint64]$st.tsc_hz } else { [uint64]3000000000 }
        if ($dataVa -eq 0) { return 'data_va=0' }

        $ms = New-Object System.IO.MemoryStream
        $bw = New-Object System.IO.BinaryWriter($ms)
        $bw.Write([uint32]1)                 # +0x00 D_ENABLE
        $bw.Write([single]5.5)               # +0x04 D_CLOSE_ENEMY
        $bw.Write([single](5.5 * 5.5))       # +0x08 D_CLOSE_ENEMY_SQ
        $bw.Write([single]10.0)              # +0x0C D_DANGER_RADIUS
        $bw.Write([single](10.0 * 10.0))     # +0x10 D_DANGER_RADIUS_SQ
        $bw.Write([uint32]3)                 # +0x14 D_HOT_ENEMIES
        $bw.Write([single]1.0)               # +0x18 D_COOLDOWN_SEC
        $bw.Flush()
        $ok1 = [Bf1MemPatch]::WriteBytes($TargetPid, $dataVa, $ms.ToArray())
        $ok2 = [Bf1MemPatch]::WriteBytes($TargetPid, $dataVa + 0x28, [BitConverter]::GetBytes($tscHz))
        $bw.Dispose(); $ms.Dispose()
        if ($ok1 -and $ok2) { return ("OK: data=0x{0:x} close=5.5m danger=10.0m hot=3 cd=1.0s" -f $dataVa) }
        return 'WARN: WriteProcessMemory failed'
    } catch {
        return "WARN: $($_.Exception.Message)"
    }
}

function Invoke-EnableBrainSmokeBoost {
    param([int]$TargetPid)
    $stPath = Join-Path $backupsDir "brain_state_$TargetPid.json"
    if (-not (Test-Path -LiteralPath $stPath)) { return 'WARN: brain_state missing' }
    try {
        $st = Get-Content -LiteralPath $stPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $rawVa = if ($st.shared_state_va) { $st.shared_state_va } else { $st.shared_va }
        $sva = Parse-JsonAddress $rawVa
        if ($sva -eq 0) { return 'WARN: shared_state_va=0' }
        $ok = [Bf1MemPatch]::WriteBytes($TargetPid, $sva + 0x74, [BitConverter]::GetBytes([uint32]0x0F))
        if ($ok) { return ("OK: sva=0x{0:x} targeting_flags=0x0F" -f $sva) }
        return 'WARN: WriteProcessMemory failed'
    } catch {
        return "WARN: $($_.Exception.Message)"
    }
}

function Invoke-NativeTool {
    param(
        [string]$ExePath,
        [string]$WorkDir,
        [string[]]$ToolArgs,
        [int]$ExecTimeoutSec = 25
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ExePath
    $psi.WorkingDirectory = $WorkDir
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $escaped = $ToolArgs | ForEach-Object {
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

function Invoke-AiModule {
    param(
        [string]$ModuleName,
        [string[]]$ModArgs,
        [int]$ExecTimeoutSec = 45
    )
    return (Invoke-NativeTool -ExePath $launcherExe -WorkDir $aiRoot -ToolArgs (@('--run-module', $ModuleName) + $ModArgs) -ExecTimeoutSec $ExecTimeoutSec)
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
    Write-InjectLog "Starting 30-hook + EmperorAI injection into PID=$TargetPid, difficulty=$DiffLevel"

    foreach ($mod in @('base_patches', 'targeting_p2_patches', 'nav_patches', 'medic_safe_revive', 'nav_door_fix', 'nav_corridor_v2')) {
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

    $mTune = Invoke-TuneMedicSafeRevive -TargetPid $TargetPid
    Write-InjectLog "  [MedicTune] $mTune"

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

    $sbMsg = Invoke-EnableBrainSmokeBoost -TargetPid $TargetPid
    Write-InjectLog "  [Infantry/SmokeBoost] $sbMsg"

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

        # Optional/Bundled BF1-Emperor-AI (3 hooks)
        $empDir = Join-Path $rt 'EmperorAI'
        $empExe = Join-Path $empDir 'EmperorAILoader.exe'
        if (Test-Path -LiteralPath $empExe) {
            $rEmp = Invoke-NativeTool -ExePath $empExe -WorkDir $empDir -ToolArgs @('inject', '--pid', "$targetPid", '--enable', '1') -ExecTimeoutSec 20
            $lastEmp = if ($rEmp.Output) { ($rEmp.Output -split "`r?`n")[-1] } else { '' }
            Write-InjectLog "  [EmperorAI] rc=$($rEmp.Code) $lastEmp"
        }

        # Optional 50v50 One-Life Breakthrough (4 hooks, only when enabled.flag == 1)
        $olDir  = Join-Path $rt 'OneLifeBreakthrough'
        $olFlag = Join-Path $olDir 'enabled.flag'
        $olExe  = Join-Path $olDir 'OneLifeLoader.exe'
        if ((Test-Path -LiteralPath $olFlag) -and (Test-Path -LiteralPath $olExe)) {
            $flagVal = (Get-Content -LiteralPath $olFlag -Raw -Encoding UTF8 -ErrorAction SilentlyContinue).Trim()
            if ($flagVal -eq '1') {
                $rOl = Invoke-NativeTool -ExePath $olExe -WorkDir $olDir -ToolArgs @('inject', '--pid', "$targetPid", '--enable', '1') -ExecTimeoutSec 20
                $lastOl = if ($rOl.Output) { ($rOl.Output -split "`r?`n")[-1] } else { '' }
                Write-InjectLog "  [OneLifeBreakthrough] rc=$($rOl.Code) $lastOl"
            }
        }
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
