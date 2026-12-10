#Requires -Version 5.1
param(
    [switch]$Enable,
    [switch]$Disable,
    [switch]$Status,
    [string]$GameDir = '',
    [string]$RuntimeDir = ''
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch {}

. (Join-Path $PSScriptRoot 'common.ps1')

$rtBase = Get-DefaultRuntimeDir -Override $RuntimeDir
$olDir  = Join-Path $rtBase 'OneLifeBreakthrough'
if (-not (Test-Path -LiteralPath (Join-Path $olDir 'OneLifeLoader.exe')) -and
    (Test-Path -LiteralPath 'Q:\BF1Launcher\OneLifeBreakthrough\OneLifeLoader.exe')) {
    $olDir = 'Q:\BF1Launcher\OneLifeBreakthrough'
}
if (-not (Test-Path -LiteralPath $olDir)) {
    New-Item -ItemType Directory -Path $olDir -Force | Out-Null
}

if ([string]::IsNullOrWhiteSpace($GameDir)) {
    $GameDir = Find-Battlefield1Dir -RuntimeDir $rtBase
}
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    Write-Host '错误：未检测到战地 1 游戏目录，请先运行「一键安装并启动.bat」或传入 -GameDir。' -ForegroundColor Red
    exit 1
}

$flagPath   = Join-Path $olDir 'enabled.flag'
$prevPath   = Join-Path $olDir 'prev_config.json'
$loaderExe  = Join-Path $olDir 'OneLifeLoader.exe'
$cfgPath    = Join-Path $GameDir 'config.txt'
$tweaksPath = Join-Path $GameDir 'bf1bot_tweaks.ini'
$utf8NoBom  = [System.Text.UTF8Encoding]::new($false)

function Update-IniSectionKeys {
    param([string]$FilePath, [hashtable]$SectionUpdates)
    if (-not (Test-Path -LiteralPath $FilePath)) { throw "Missing file: $FilePath" }
    $lines = [System.IO.File]::ReadAllLines($FilePath, $utf8NoBom)
    $out = New-Object System.Collections.Generic.List[string]
    $curSec = ''
    $seenSections = @{}
    $seenKeys = @{}

    foreach ($raw in $lines) {
        if ($raw -match '^\s*\[([^\]]+)\]\s*$') {
            if ($curSec -and $SectionUpdates.ContainsKey($curSec)) {
                $targetMap = $SectionUpdates[$curSec]
                foreach ($k in $targetMap.Keys) {
                    if (-not $seenKeys["$curSec|$k"]) { $out.Add("$k=$($targetMap[$k])") }
                }
            }
            $curSec = $Matches[1].Trim()
            foreach ($sk in $SectionUpdates.Keys) {
                if ($sk -ieq $curSec) { $curSec = $sk; break }
            }
            $seenSections[$curSec] = $true
            $out.Add($raw)
            continue
        }
        if ($curSec -and $SectionUpdates.ContainsKey($curSec) -and $raw -match '^\s*([A-Za-z0-9_]+)\s*=') {
            $kRaw = $Matches[1]
            $targetMap = $SectionUpdates[$curSec]
            $matchedKey = $null
            foreach ($tk in $targetMap.Keys) {
                if ($tk -ieq $kRaw) { $matchedKey = $tk; break }
            }
            if ($matchedKey) {
                $out.Add("$matchedKey=$($targetMap[$matchedKey])")
                $seenKeys["$curSec|$matchedKey"] = $true
                continue
            }
        }
        $out.Add($raw)
    }
    if ($curSec -and $SectionUpdates.ContainsKey($curSec)) {
        $targetMap = $SectionUpdates[$curSec]
        foreach ($k in $targetMap.Keys) {
            if (-not $seenKeys["$curSec|$k"]) { $out.Add("$k=$($targetMap[$k])") }
        }
    }
    foreach ($sk in $SectionUpdates.Keys) {
        if (-not $seenSections[$sk]) {
            $out.Add('')
            $out.Add("[$sk]")
            foreach ($k in $SectionUpdates[$sk].Keys) { $out.Add("$k=$($SectionUpdates[$sk][$k])") }
        }
    }
    [System.IO.File]::WriteAllLines($FilePath, $out, $utf8NoBom)
}

function Read-SafeGameSettings {
    $res = @{
        Mode = 'Conquest0'
        Count = '63'
        InitialTickets = '-1'
        Battalion2Tickets = '-1'
        Battalion3Tickets = '-1'
        Battalion4Tickets = '-1'
        SectorMinimumTickets = '-1'
        RetreatKillTickets = '-1'
        MatchPlayerLimit = '0'
    }
    if (Test-Path -LiteralPath $cfgPath) {
        $sec = ''
        foreach ($l in [System.IO.File]::ReadAllLines($cfgPath, $utf8NoBom)) {
            if ($l -match '^\s*\[([^\]]+)\]\s*$') { $sec = $Matches[1].Trim(); continue }
            if ($l -match '^\s*([A-Za-z0-9_]+)\s*=\s*(.*)$') {
                $k = $Matches[1]; $v = $Matches[2].Trim()
                if ($sec -ieq 'Match' -and $k -ieq 'Mode') { $res.Mode = $v }
                elseif ($sec -ieq 'Bots' -and $k -ieq 'Count') { $res.Count = $v }
                elseif ($sec -ieq 'Operations' -and $res.ContainsKey($k)) { $res[$k] = $v }
            }
        }
    }
    if (Test-Path -LiteralPath $tweaksPath) {
        foreach ($l in [System.IO.File]::ReadAllLines($tweaksPath, $utf8NoBom)) {
            if ($l -match '^\s*match_player_limit\s*=\s*(\d+)') { $res.MatchPlayerLimit = $Matches[1] }
        }
    }
    return $res
}

if ($Status -or (-not $Enable -and -not $Disable)) {
    $curFlag = if (Test-Path -LiteralPath $flagPath) { (Get-Content -LiteralPath $flagPath -Raw).Trim() } else { '0' }
    $cur = Read-SafeGameSettings
    Write-Host '=== 50v50 一命突破模组状态 ===' -ForegroundColor Cyan
    Write-Host "  运行时目录         : $olDir"
    Write-Host "  enabled.flag       : $curFlag"
    Write-Host "  [Match] Mode       : $($cur.Mode)"
    Write-Host "  [Bots] Count       : $($cur.Count) (总人数=$($([int]$cur.Count + 1)))"
    Write-Host "  [Operations] Init  : $($cur.InitialTickets) | MinSector=$($cur.SectorMinimumTickets) | RetreatKill=$($cur.RetreatKillTickets)"
    Write-Host "  match_player_limit : $($cur.MatchPlayerLimit)"
    $procs = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0 -and (Test-Path -LiteralPath $loaderExe)) {
        foreach ($p in $procs) { & $loaderExe status --pid $p.Id }
    } else {
        Write-Host '  当前无运行中的 BF1OFFLINE.exe 进程（或尚未部署 OneLifeLoader.exe）。' -ForegroundColor Yellow
    }
    exit 0
}

if ($Enable) {
    Write-Host '=== 正在开启【50v50 一命突破模式】模组 ===' -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $prevPath)) {
        $prev = Read-SafeGameSettings
        if ($prev.Mode -ne 'Breakthrough0' -or $prev.Count -ne '99') {
            [System.IO.File]::WriteAllText($prevPath, ($prev | ConvertTo-Json), $utf8NoBom)
        }
    }

    Update-IniSectionKeys -FilePath $cfgPath -SectionUpdates @{
        'Match' = [ordered]@{ 'Mode' = 'Breakthrough0' }
        'Bots'  = [ordered]@{ 'Count' = '99' }
        'Operations' = [ordered]@{
            'InitialTickets'       = '100'
            'Battalion2Tickets'    = '100'
            'Battalion3Tickets'    = '100'
            'Battalion4Tickets'    = '100'
            'SectorMinimumTickets' = '100'
            'RetreatKillTickets'   = '0'
        }
    }
    if (Test-Path -LiteralPath $tweaksPath) {
        Update-IniSectionKeys -FilePath $tweaksPath -SectionUpdates @{
            'teams' = [ordered]@{ 'match_player_limit' = '100' }
        }
    }

    [System.IO.File]::WriteAllText($flagPath, '1', $utf8NoBom)
    Write-Host '[1/2] 已安全配置 config.txt (Breakthrough0 + Count=99 + Operations 100兵力) 与 match_player_limit=100（未触动账号密码）。' -ForegroundColor Green

    $procs = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0 -and (Test-Path -LiteralPath $loaderExe)) {
        foreach ($p in $procs) {
            $stateJson = Join-Path $olDir "state_$($p.Id).json"
            if (Test-Path -LiteralPath $stateJson) {
                & $loaderExe enable --pid $p.Id 1
            } else {
                & $loaderExe inject --pid $p.Id --enable 1
            }
        }
        Write-Host '[2/2] 已向运行中的游戏实时激活一命突破模组。' -ForegroundColor Green
    } else {
        Write-Host '[2/2] 已开启自动挂载，下次启动游戏即进入 50v50 一命突破模式。' -ForegroundColor Green
    }
    exit 0
}

if ($Disable) {
    Write-Host '=== 正在关闭【一命突破模式】并恢复普通配置 ===' -ForegroundColor Cyan
    $restore = @{
        Mode = 'Conquest0'
        Count = '63'
        InitialTickets = '-1'
        Battalion2Tickets = '-1'
        Battalion3Tickets = '-1'
        Battalion4Tickets = '-1'
        SectorMinimumTickets = '-1'
        RetreatKillTickets = '-1'
        MatchPlayerLimit = '0'
    }
    if (Test-Path -LiteralPath $prevPath) {
        try {
            $saved = Get-Content -LiteralPath $prevPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @($restore.Keys)) {
                if ($saved.PSObject.Properties[$k]) { $restore[$k] = [string]$saved.$k }
            }
        } catch {}
    }

    Update-IniSectionKeys -FilePath $cfgPath -SectionUpdates @{
        'Match' = [ordered]@{ 'Mode' = $restore.Mode }
        'Bots'  = [ordered]@{ 'Count' = $restore.Count }
        'Operations' = [ordered]@{
            'InitialTickets'       = $restore.InitialTickets
            'Battalion2Tickets'    = $restore.Battalion2Tickets
            'Battalion3Tickets'    = $restore.Battalion3Tickets
            'Battalion4Tickets'    = $restore.Battalion4Tickets
            'SectorMinimumTickets' = $restore.SectorMinimumTickets
            'RetreatKillTickets'   = $restore.RetreatKillTickets
        }
    }
    if (Test-Path -LiteralPath $tweaksPath) {
        Update-IniSectionKeys -FilePath $tweaksPath -SectionUpdates @{
            'teams' = [ordered]@{ 'match_player_limit' = $restore.MatchPlayerLimit }
        }
    }

    [System.IO.File]::WriteAllText($flagPath, '0', $utf8NoBom)
    Write-Host "[1/2] 已恢复 config.txt (Mode=$($restore.Mode), Count=$($restore.Count)) 与 match_player_limit=$($restore.MatchPlayerLimit)。" -ForegroundColor Green

    $procs = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
    if ($procs.Count -gt 0 -and (Test-Path -LiteralPath $loaderExe)) {
        foreach ($p in $procs) { & $loaderExe rollback --pid $p.Id }
        Write-Host '[2/2] 已热卸载运行中游戏的一命突破 Hook。' -ForegroundColor Green
    }
    exit 0
}
