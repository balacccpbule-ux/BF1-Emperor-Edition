param(
    [string]$GameDir,
    [string]$RuntimeDir,
    [int]$Difficulty = 4,
    [int]$BotCount = 79,
    [string]$Proxy,
    [switch]$SkipReShade,
    [switch]$SkipSteam,
    [switch]$SkipProfSave,
    [switch]$SkipDownload,
    [switch]$NonInteractive,
    [switch]$DryRun,
    [switch]$AutoLaunch
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch {}

. (Join-Path $PSScriptRoot 'common.ps1')

$repoRoot = Get-EmperorRepoRoot
$manifest = Get-EmperorManifest
$rt = Get-DefaultRuntimeDir -Override $RuntimeDir
$GameDir = Find-Battlefield1Dir -Override $GameDir -RuntimeDir $rt
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    Write-Host '错误：未自动检测到《战地 1》安装目录，请通过 -GameDir "路径" 指定。' -ForegroundColor Red
    if (-not $NonInteractive -and -not $DryRun) { [void](Read-Host '按回车键退出...') }
    exit 1
}

$steamDir = Find-SteamDir -RuntimeDir $rt
$accountId = if ($steamDir) { Find-SteamAccountId -SteamDir $steamDir } else { $null }
$threads = Get-RecommendedThreads
$effProxy = Get-EffectiveProxy -ExplicitProxy $Proxy

$hasFullOfflineBase = $true
foreach ($baseFile in @('BF1OFFLINE.exe', 'bf1bot.dll', 'navigation.bf1pack', '2042LSX.dll', 'dbdata.dll')) {
    if (-not (Test-Path -LiteralPath (Join-Path $GameDir $baseFile))) {
        $hasFullOfflineBase = $false
        break
    }
}
$upstreamChoice = if ($hasFullOfflineBase) { $manifest.upstream.portable } else { $manifest.upstream.full }

Write-Host '================================================' -ForegroundColor Cyan
Write-Host "  战地™1 (帝皇版) 一键部署安装程序 v$($manifest.version)" -ForegroundColor Cyan
Write-Host '================================================' -ForegroundColor Cyan
Write-Host "  游戏目录   : $GameDir"
Write-Host "  运行时目录 : $rt"
Write-Host "  CPU 线程数 : $threads (user.cfg 自适应)"
Write-Host "  AI 难度    : $Difficulty (0=超新,1=新,2=无限,3=难,4=地狱)"
Write-Host "  默认人数   : $($BotCount + 1) 人 ([Bots] Count=$BotCount)"
Write-Host "  上游包选择 : $($upstreamChoice.fileName) ($([Math]::Round($upstreamChoice.size / 1MB, 1)) MB)"
Write-Host "  帝皇AI模块 : BF1-Emperor-AI $($manifest.emperorAi.tag) (3 hooks: 254人全覆盖/对冲/反攻/二阶脱困/倒地救护)"
Write-Host "  一命突破   : BF1-OneLife-Breakthrough (4 hooks 可选模块, 默认关闭)"
Write-Host "  Steam 绑定 : $(if ($SkipSteam) { '跳过' } elseif ($steamDir -and $accountId) { "$steamDir (Account $accountId)" } else { '未检测到 Steam，将跳过' })"
if ($effProxy) { Write-Host "  下载代理   : $effProxy" }

if ($DryRun) {
    Write-Host ''
    & (Join-Path $PSScriptRoot 'apply_configs.ps1') -GameDir $GameDir -BotCount $BotCount -SkipReShade:$SkipReShade -SkipProfSave:$SkipProfSave -DryRun
    if (-not $SkipSteam -and $steamDir -and $accountId) {
        & (Join-Path $PSScriptRoot 'bind_steam.ps1') -RuntimeDir $rt -GameDir $GameDir -SteamDir $steamDir -AccountId $accountId -DryRun
    }
    Write-Host '[DryRun] setup.ps1 预检完成，未改动任何文件。' -ForegroundColor Green
    exit 0
}

# 1. Create Normal-IL runtime directory and stage scripts
if (-not (Test-Path -LiteralPath $rt)) { New-Item -ItemType Directory -Path $rt -Force | Out-Null }
$cacheDir = Join-Path $rt 'cache'
if (-not (Test-Path -LiteralPath $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }

$utf8Bom = [System.Text.UTF8Encoding]::new($true)
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Copy-LockedSafeFile {
    param([string]$SrcPath, [string]$DstPath)
    if (-not (Test-Path -LiteralPath $SrcPath)) { return $false }
    $dstDir = Split-Path -Parent $DstPath
    if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
    $oldPath = "$DstPath.old"
    if (Test-Path -LiteralPath $oldPath) { Remove-Item -LiteralPath $oldPath -Force -ErrorAction SilentlyContinue }
    try {
        Copy-Item -LiteralPath $SrcPath -Destination $DstPath -Force -ErrorAction Stop
    } catch {
        if (Test-Path -LiteralPath $DstPath) {
            $bakPath = if (Test-Path -LiteralPath $oldPath) { "$DstPath.old.$(Get-Date -Format 'yyyyMMddHHmmss')" } else { $oldPath }
            Move-Item -LiteralPath $DstPath -Destination $bakPath -Force
        }
        Copy-Item -LiteralPath $SrcPath -Destination $DstPath -Force
    }
    return $true
}

Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'inject_enhanced_ai.ps1') -Destination (Join-Path $rt 'inject_enhanced_ai.ps1') -Force
[System.IO.File]::WriteAllText((Join-Path $rt 'ai_difficulty.txt'), [string]$Difficulty, $utf8NoBom)

$launchScriptPath = Join-Path $PSScriptRoot 'launch.ps1'
$shimContent = "& `"$launchScriptPath`" -SteamWait -RuntimeDir `"$rt`" -GameDir `"$GameDir`"`r`nexit `$LASTEXITCODE`r`n"
[System.IO.File]::WriteAllText((Join-Path $rt 'bf1_steam_launch.ps1'), $shimContent, $utf8Bom)

# 2. Download & deploy upstream BF1Bot-AI-Enhanced
$aiRoot = Join-Path $rt 'BF1BotAI'
if (-not $SkipDownload) {
    $zipDest = Join-Path $cacheDir $upstreamChoice.fileName
    Invoke-DownloadFileWithVerify -Url $upstreamChoice.url -DestPath $zipDest -ExpectedSha256 $upstreamChoice.sha256 -ProxyUrl $effProxy

    $extractTmp = Join-Path $cacheDir 'extract_tmp'
    if (Test-Path -LiteralPath $extractTmp) { Remove-Item -LiteralPath $extractTmp -Recurse -Force }
    Write-Host "  [解压] 正在解压 $($upstreamChoice.fileName)..." -ForegroundColor Cyan
    Expand-Archive -LiteralPath $zipDest -DestinationPath $extractTmp -Force

    $launcherFound = Get-ChildItem -LiteralPath $extractTmp -Filter 'BF1BotLauncher.exe' -Recurse -File | Select-Object -First 1
    if ($null -eq $launcherFound) {
        Write-Host '错误：压缩包内未找到 BF1BotLauncher.exe。' -ForegroundColor Red
        exit 2
    }
    $srcAiRoot = $launcherFound.DirectoryName
    if (Test-Path -LiteralPath $aiRoot) {
        $backupStaged = Join-Path $aiRoot 'backups'
        if (Test-Path -LiteralPath $backupStaged) {
            Copy-Item -LiteralPath $backupStaged -Destination (Join-Path $cacheDir 'backups_keep') -Recurse -Force
        }
        Remove-Item -LiteralPath $aiRoot -Recurse -Force
    }
    Move-Item -LiteralPath $srcAiRoot -Destination $aiRoot -Force
    if (Test-Path -LiteralPath (Join-Path $cacheDir 'backups_keep')) {
        if (-not (Test-Path -LiteralPath (Join-Path $aiRoot 'backups'))) {
            New-Item -ItemType Directory -Path (Join-Path $aiRoot 'backups') -Force | Out-Null
        }
        Copy-Item -LiteralPath (Join-Path $cacheDir 'backups_keep\*') -Destination (Join-Path $aiRoot 'backups') -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $cacheDir 'backups_keep') -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $extractTmp) { Remove-Item -LiteralPath $extractTmp -Recurse -Force -ErrorAction SilentlyContinue }

    # Deploy offline_base if installing Full
    $offlineBaseSrc = Join-Path $aiRoot 'release_assets\offline_base'
    if (-not $hasFullOfflineBase -and (Test-Path -LiteralPath $offlineBaseSrc)) {
        $dbOrig = Join-Path $GameDir 'dbdata.dll'
        $dbBak = Join-Path $GameDir 'dbdata.dll.online_bak'
        if ((Test-Path -LiteralPath $dbOrig) -and -not (Test-Path -LiteralPath $dbBak)) {
            Copy-Item -LiteralPath $dbOrig -Destination $dbBak -Force
        }
        foreach ($bf in @('BF1OFFLINE.exe', 'bf1bot.dll', 'navigation.bf1pack', '2042LSX.dll', 'dbdata.dll', '_FUCK_EA_App.reg')) {
            $sf = Join-Path $offlineBaseSrc $bf
            if (Test-Path -LiteralPath $sf) {
                Copy-Item -LiteralPath $sf -Destination (Join-Path $GameDir $bf) -Force
            }
        }
        Write-Host '  [底座] 已部署官方离线底座文件（原版 dbdata.dll 已备份为 dbdata.dll.online_bak）。' -ForegroundColor Green
    }

    # Deploy Layer 1 third_party_3.6.14
    $layer1Src = Join-Path $aiRoot 'release_assets\third_party_3.6.14'
    if (Test-Path -LiteralPath $layer1Src) {
        foreach ($lf in @('dinput8.dll', 'bf1bot_patches.txt', 'bf1bot_spot.ini')) {
            $lsf = Join-Path $layer1Src $lf
            if (Test-Path -LiteralPath $lsf) {
                Copy-Item -LiteralPath $lsf -Destination (Join-Path $GameDir $lf) -Force
            }
        }
        Write-Host '  [Layer1] 已部署 third_party_3.6.14 核心补丁。' -ForegroundColor Green
    }
} elseif (-not (Test-Path -LiteralPath (Join-Path $aiRoot 'BF1BotLauncher.exe'))) {
    Write-Host "提示：已指定 -SkipDownload 且 $aiRoot 尚未安装 BF1BotLauncher.exe。" -ForegroundColor Yellow
}

# 2b. Deploy BF1-Emperor-AI (3 hooks) into Normal-IL runtime dir
$empDir = Join-Path $rt 'EmperorAI'
$empPayload = Join-Path $repoRoot 'payload\emperor_ai'
if ((Test-Path -LiteralPath (Join-Path $empPayload 'bf1_emperor_ai.dll')) -and
    (Test-Path -LiteralPath (Join-Path $empPayload 'EmperorAILoader.exe'))) {
    [void](Copy-LockedSafeFile -SrcPath (Join-Path $empPayload 'bf1_emperor_ai.dll') -DstPath (Join-Path $empDir 'bf1_emperor_ai.dll'))
    [void](Copy-LockedSafeFile -SrcPath (Join-Path $empPayload 'EmperorAILoader.exe') -DstPath (Join-Path $empDir 'EmperorAILoader.exe'))
    Write-Host "  [EmperorAI] 已从内置 payload 部署 BF1-Emperor-AI $($manifest.emperorAi.tag) 到 $empDir" -ForegroundColor Green
} elseif (-not $SkipDownload -and $manifest.emperorAi -and $manifest.emperorAi.url) {
    $empZip = Join-Path $cacheDir $manifest.emperorAi.fileName
    Invoke-DownloadFileWithVerify -Url $manifest.emperorAi.url -DestPath $empZip -ExpectedSha256 $manifest.emperorAi.sha256 -ProxyUrl $effProxy
    $empTmp = Join-Path $cacheDir 'emperor_ai_tmp'
    if (Test-Path -LiteralPath $empTmp) { Remove-Item -LiteralPath $empTmp -Recurse -Force }
    Expand-Archive -LiteralPath $empZip -DestinationPath $empTmp -Force
    $empDllSrc = Get-ChildItem -LiteralPath $empTmp -Filter 'bf1_emperor_ai.dll' -Recurse -File | Select-Object -First 1
    $empExeSrc = Get-ChildItem -LiteralPath $empTmp -Filter 'EmperorAILoader.exe' -Recurse -File | Select-Object -First 1
    if ($empDllSrc -and $empExeSrc) {
        [void](Copy-LockedSafeFile -SrcPath $empDllSrc.FullName -DstPath (Join-Path $empDir 'bf1_emperor_ai.dll'))
        [void](Copy-LockedSafeFile -SrcPath $empExeSrc.FullName -DstPath (Join-Path $empDir 'EmperorAILoader.exe'))
        Write-Host "  [EmperorAI] 已从官方 Release 下载并部署 BF1-Emperor-AI $($manifest.emperorAi.tag)" -ForegroundColor Green
    }
    if (Test-Path -LiteralPath $empTmp) { Remove-Item -LiteralPath $empTmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# 2c. Deploy optional 40v40 One-Life Breakthrough (4 hooks) into Normal-IL runtime dir
$olDir = Join-Path $rt 'OneLifeBreakthrough'
$olPayload = Join-Path $repoRoot 'payload\onelife'
if ((Test-Path -LiteralPath (Join-Path $olPayload 'bf1_onelife_breakthrough.dll')) -and
    (Test-Path -LiteralPath (Join-Path $olPayload 'OneLifeLoader.exe'))) {
    [void](Copy-LockedSafeFile -SrcPath (Join-Path $olPayload 'bf1_onelife_breakthrough.dll') -DstPath (Join-Path $olDir 'bf1_onelife_breakthrough.dll'))
    [void](Copy-LockedSafeFile -SrcPath (Join-Path $olPayload 'OneLifeLoader.exe') -DstPath (Join-Path $olDir 'OneLifeLoader.exe'))
    $olFlagPath = Join-Path $olDir 'enabled.flag'
    if (-not (Test-Path -LiteralPath $olFlagPath)) {
        [System.IO.File]::WriteAllText($olFlagPath, '0', $utf8NoBom)
    }
    Write-Host "  [OneLife] 已部署 40v40 一命突破可选模块到 $olDir" -ForegroundColor Green
}

# 3. Apply all Emperor configs (user.cfg, bf1bot_tweaks.ini, config.txt [Bots], PROFSAVE_profile, ReShade)
& (Join-Path $PSScriptRoot 'apply_configs.ps1') -GameDir $GameDir -BotCount $BotCount -SkipReShade:$SkipReShade -SkipProfSave:$SkipProfSave

# 4. Save state.json
$stObj = Read-EmperorState -RuntimeDir $rt
$stHash = [ordered]@{}
if ($stObj) {
    foreach ($p in $stObj.PSObject.Properties) { $stHash[$p.Name] = $p.Value }
}
$stHash['version'] = [string]$manifest.version
$stHash['gameDir'] = $GameDir
$stHash['runtimeDir'] = $rt
$stHash['difficulty'] = $Difficulty
$stHash['botCount'] = $BotCount
$stHash['installedAt'] = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
if ($steamDir) { $stHash['steamDir'] = $steamDir }
if ($accountId) { $stHash['steamAccountId'] = $accountId }
Save-EmperorState -RuntimeDir $rt -State $stHash

# 5. Bind Steam shortcut safely
if (-not $SkipSteam -and $steamDir -and $accountId) {
    $runningBf1 = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
    if ($runningBf1.Count -gt 0) {
        Write-Host "[Steam] 检测到 BF1OFFLINE.exe (PID $($runningBf1[0].Id)) 正在运行，跳过重启 Steam；下次关游启动时会自动完成绑定。" -ForegroundColor Yellow
    } else {
        & (Join-Path $PSScriptRoot 'bind_steam.ps1') -RuntimeDir $rt -GameDir $GameDir -SteamDir $steamDir -AccountId $accountId
    }
}

# 6. Create shortcut in repo root
$ws = New-Object -ComObject WScript.Shell
$lnkPath = Join-Path $repoRoot '战地1 帝皇版.lnk'
$sc = $ws.CreateShortcut($lnkPath)
$sc.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$sc.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$launchScriptPath`" -RuntimeDir `"$rt`""
$sc.WorkingDirectory = $rt
$bf1Icon = Join-Path $GameDir 'BF1OFFLINE.exe'
if (Test-Path -LiteralPath $bf1Icon) { $sc.IconLocation = "$bf1Icon,0" }
$sc.Description = '快速启动 战地™1 (帝皇版)'
$sc.Save()
Write-Host "已生成快捷方式: $lnkPath" -ForegroundColor Green

# 7. Credential check before optional AutoLaunch
$credStatus = Get-ConfigCredentialsStatus -GameDir $GameDir
if ($credStatus -ne 'CONFIGURED') {
    $cfgPath = Join-Path $GameDir 'config.txt'
    Write-Host ''
    Write-Host '【重要提示】游戏目录 config.txt 尚未填写你的 EA 离线登录账号密码！' -ForegroundColor Yellow
    Write-Host "请编辑 $cfgPath 中的 EA_email= 与 EA_password=。" -ForegroundColor Yellow
    if ($AutoLaunch -and -not $NonInteractive) {
        Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$cfgPath`""
        [void](Read-Host '请在记事本中填好并保存后，按回车继续启动游戏...')
    }
}

if ($AutoLaunch) {
    $credNow = Get-ConfigCredentialsStatus -GameDir $GameDir
    if ($NonInteractive -and $credNow -ne 'CONFIGURED') {
        Write-Host '[NonInteractive] 安装完成，但 config.txt 凭据仍为占位符，跳过自动拉起游戏（请先填写 EA_email / EA_password）。' -ForegroundColor Yellow
        exit 0
    }
    & $launchScriptPath -RuntimeDir $rt -GameDir $GameDir
    exit $LASTEXITCODE
}

Write-Host '=== 战地™1 (帝皇版) 部署完成！===' -ForegroundColor Green
exit 0
