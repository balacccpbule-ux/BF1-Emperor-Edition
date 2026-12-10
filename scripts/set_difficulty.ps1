param(
    [int]$Level = -1,
    [string]$RuntimeDir
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$rt = Get-DefaultRuntimeDir -Override $RuntimeDir
$diffNames = @{
    0 = 'supernoob (超新手)'
    1 = 'noob (新手)'
    2 = 'nolimit (无限制)'
    3 = 'hard (困难)'
    4 = 'hell (地狱 · 最高)'
}

if ($Level -lt 0 -or $Level -gt 4) {
    Write-Host '=== 战地™1 (帝皇版) AI 难度调节 ===' -ForegroundColor Cyan
    foreach ($k in 0..4) {
        Write-Host ("  [$k] " + $diffNames[$k])
    }
    $sel = Read-Host '请输入难度编号 (0-4，回车默认 4=地狱)'
    if ([string]::IsNullOrWhiteSpace($sel)) {
        $Level = 4
    } else {
        $parsed = -1
        if (-not [int]::TryParse($sel.Trim(), [ref]$parsed) -or $parsed -lt 0 -or $parsed -gt 4) {
            Write-Host '无效编号，已取消。' -ForegroundColor Red
            exit 1
        }
        $Level = $parsed
    }
}

if (-not (Test-Path -LiteralPath $rt)) { New-Item -ItemType Directory -Path $rt -Force | Out-Null }
$diffFile = Join-Path $rt 'ai_difficulty.txt'
[System.IO.File]::WriteAllText($diffFile, [string]$Level, [System.Text.UTF8Encoding]::new($false))

$stObj = Read-EmperorState -RuntimeDir $rt
if ($stObj) {
    $stHash = [ordered]@{}
    foreach ($p in $stObj.PSObject.Properties) { $stHash[$p.Name] = $p.Value }
    $stHash['difficulty'] = $Level
    Save-EmperorState -RuntimeDir $rt -State $stHash
}
Write-Host "已写入持久化难度: $Level ($($diffNames[$Level])) -> $diffFile" -ForegroundColor Green

$procs = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
$launcherExe = Join-Path $rt 'BF1BotAI\BF1BotLauncher.exe'
$aiRoot = Join-Path $rt 'BF1BotAI'
if ($procs.Count -gt 0 -and (Test-Path -LiteralPath $launcherExe)) {
    foreach ($proc in $procs) {
        Write-Host "检测到运行中的 BF1OFFLINE.exe (PID $($proc.Id))，正在热切换..." -ForegroundColor Yellow
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $launcherExe
        $psi.WorkingDirectory = $aiRoot
        $psi.Arguments = "--run-module brain_loader --pid $($proc.Id) difficulty $Level"
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $out = $p.StandardOutput.ReadToEnd() + "`n" + $p.StandardError.ReadToEnd()
        $p.WaitForExit(15000) | Out-Null
        Write-Host $out.Trim() -ForegroundColor Green
    }
} elseif ($procs.Count -gt 0) {
    Write-Host '提示：游戏运行中，但未在运行时目录找到 BF1BotLauncher.exe，新难度将在下次安装/启动后生效。' -ForegroundColor Yellow
}

exit 0
