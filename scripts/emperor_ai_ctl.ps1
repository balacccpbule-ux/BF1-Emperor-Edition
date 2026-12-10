#Requires -Version 5.1
param(
    [ValidateSet('wait', 'inject', 'status', 'order', 'rollback')]
    [string]$Action = 'status',
    [string]$Order = '',
    [string]$RuntimeDir = '',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch {}

. (Join-Path $PSScriptRoot 'common.ps1')

$rt = Get-DefaultRuntimeDir -Override $RuntimeDir
$cands = @(
    (Join-Path $rt 'EmperorAI'),
    'Q:\BF1Launcher\EmperorAI',
    (Join-Path (Get-EmperorRepoRoot) 'payload\emperor_ai')
)
$empDir = $null
foreach ($d in $cands) {
    if ((Test-Path -LiteralPath (Join-Path $d 'EmperorAILoader.exe')) -and
        (Test-Path -LiteralPath (Join-Path $d 'bf1_emperor_ai.dll'))) {
        $empDir = $d
        break
    }
}

if (-not $empDir) {
    Write-Host '错误：未找到帝皇 AI 组件 (EmperorAILoader.exe)，请先运行「一键安装并启动.bat」。' -ForegroundColor Red
    exit 1
}

if ($DryRun) {
    Write-Host "[DryRun] Action=$Action EmperorDir=$empDir" -ForegroundColor Green
    exit 0
}

$loaderExe = Join-Path $empDir 'EmperorAILoader.exe'
switch ($Action) {
    'inject'   { & $loaderExe inject --enable 1; exit $LASTEXITCODE }
    'wait'     { & $loaderExe inject --enable 1; exit $LASTEXITCODE }
    'status'   { & $loaderExe status; exit $LASTEXITCODE }
    'rollback' { & $loaderExe rollback; exit $LASTEXITCODE }
    'order' {
        $ord = $Order.Trim().ToLowerInvariant()
        if ([string]::IsNullOrWhiteSpace($ord)) {
            Write-Host '=== 战地™1 (帝皇版) 战术指令切换 ===' -ForegroundColor Cyan
            Write-Host '  [1] AUTO   — 自动智能分路 + 4 名贴身近卫 (游戏内热键 F11)'
            Write-Host '  [2] FOLLOW — 10 人小队贴身护卫跟随玩家 (游戏内热键 F9)'
            Write-Host '  [3] CHARGE — 全军全线突击冲点 (游戏内热键 F10)'
            $ch = Read-Host '请输入指令编号 (1/2/3，回车默认 1)'
            if ($ch -eq '2') { $ord = 'follow' }
            elseif ($ch -eq '3') { $ord = 'charge' }
            else { $ord = 'auto' }
        }
        & $loaderExe order $ord
        exit $LASTEXITCODE
    }
}
