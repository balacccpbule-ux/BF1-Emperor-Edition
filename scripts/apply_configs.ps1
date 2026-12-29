param(
    [string]$GameDir,
    [int]$BotCount = 79,
    [switch]$SkipReShade,
    [switch]$SkipProfSave,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'weapon_profile.ps1')

$repoRoot = Get-EmperorRepoRoot
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    $GameDir = Find-Battlefield1Dir -RuntimeDir (Get-DefaultRuntimeDir)
}
if ([string]::IsNullOrWhiteSpace($GameDir) -or -not (Test-Path -LiteralPath $GameDir)) {
    Write-Host '错误：未找到战地 1 游戏目录，请通过 -GameDir 参数指定。' -ForegroundColor Red
    exit 1
}

$configsDir = Join-Path $repoRoot 'configs'
$threads = Get-RecommendedThreads
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

Write-Host "=== 应用帝皇版性能与画质配置 ($GameDir) ===" -ForegroundColor Cyan

# 1. user.cfg (Frostbite CPU threads)
$userCfgTpl = Get-Content -LiteralPath (Join-Path $configsDir 'user.cfg.template') -Raw -Encoding UTF8
$userCfgContent = ($userCfgTpl -replace '\{\{THREADS\}\}', [string]$threads).TrimEnd() + "`r`n"
$userCfgPath = Join-Path $GameDir 'user.cfg'
if ($DryRun) {
    Write-Host "[DryRun] 将写入 $userCfgPath (Thread.ProcessorCount=$threads)" -ForegroundColor Cyan
} else {
    if ((Test-Path -LiteralPath $userCfgPath) -and -not (Test-Path -LiteralPath "$userCfgPath.bak_emperor")) {
        Copy-Item -LiteralPath $userCfgPath -Destination "$userCfgPath.bak_emperor" -Force
    }
    [System.IO.File]::WriteAllText($userCfgPath, $userCfgContent, $utf8NoBom)
    Write-Host "[1/5] 已写入 user.cfg (自适应线程数: $threads)" -ForegroundColor Green
}

# 2. bf1bot_tweaks.ini
$tweaksSrc = Join-Path $configsDir 'bf1bot_tweaks.ini'
$tweaksDst = Join-Path $GameDir 'bf1bot_tweaks.ini'
$targetPlayerLimit = $BotCount + 1
$weaponProfile = Get-EmperorWeaponProfile -GameDir $GameDir
if ($DryRun) {
    Write-Host "[DryRun] 将部署 $tweaksDst (match_player_limit=$targetPlayerLimit)" -ForegroundColor Cyan
} else {
    $tLines = [System.IO.File]::ReadAllLines($tweaksSrc, $utf8NoBom)
    for ($ti = 0; $ti -lt $tLines.Length; $ti++) {
        if ($tLines[$ti] -match '^\s*match_player_limit\s*=') {
            $tLines[$ti] = "match_player_limit=$targetPlayerLimit"
        }
    }
    if ($weaponProfile) {
        $previous = if ([IO.File]::Exists($tweaksDst)) { [IO.File]::ReadAllText($tweaksDst) } else { '' }
        $merged = Merge-EmperorWeaponRules -Text (($tLines -join "`r`n") + "`r`n") -Previous $previous -Expanded:([IO.File]::Exists((Join-Path $GameDir 'ModData\Emperor\arsenal-208.json')))
        [IO.File]::WriteAllText($tweaksDst,$merged,$utf8NoBom)
    } else {
        [System.IO.File]::WriteAllLines($tweaksDst, $tLines, $utf8NoBom)
    }
    Write-Host "[2/5] 已应用 bf1bot_tweaks.ini（性能调度 + P核/L3亲和性 + 载具/步兵脱困优化 + match_player_limit=$targetPlayerLimit）" -ForegroundColor Green
}

# 3. config.txt ([Bots] safe update without ever touching credentials)
$cfgDst = Join-Path $GameDir 'config.txt'
$cfgTpl = Join-Path $configsDir 'config.example.txt'
$desiredBots = [ordered]@{
    'Count'                 = [string]$BotCount
    'BayonetCharge'         = '1'
    'AimErrorPercent'       = '45'
    'ArmorResponse'         = '1'
    'DefenderCounterattack' = '1'
    'Squad'                 = '1'
}
if ($DryRun) {
    Write-Host "[DryRun] 将安全更新 $cfgDst 的 [Bots] Count=$BotCount（不改动账号密码）" -ForegroundColor Cyan
} else {
    if (-not (Test-Path -LiteralPath $cfgDst)) {
        $tplLines = [System.IO.File]::ReadAllLines($cfgTpl, $utf8NoBom)
        $outLines = New-Object System.Collections.Generic.List[string]
        foreach ($l in $tplLines) {
            if ($l -match '^\s*Count\s*=') { $outLines.Add("Count=$BotCount") }
            else { $outLines.Add($l) }
        }
        [System.IO.File]::WriteAllLines($cfgDst, $outLines, $utf8NoBom)
        Write-Host "[3/5] 已生成 config.txt 模板 ([Bots] Count=$BotCount，请填入 EA 测试账号凭据)" -ForegroundColor Yellow
    } else {
        $lines = [System.IO.File]::ReadAllLines($cfgDst, $utf8NoBom)
        $out = New-Object System.Collections.Generic.List[string]
        $inBots = $false
        $seenBotsSection = $false
        $seenKeys = @{}
        foreach ($line in $lines) {
            if ($line -match '^\s*\[([^\]]+)\]\s*$') {
                if ($inBots) {
                    foreach ($k in $desiredBots.Keys) {
                        if (-not $seenKeys.ContainsKey($k)) { $out.Add("$k=$($desiredBots[$k])") }
                    }
                }
                $sec = $Matches[1].Trim()
                $inBots = ($sec -ieq 'Bots')
                if ($inBots) { $seenBotsSection = $true }
                $out.Add($line)
                continue
            }
            if ($inBots -and $line -match '^\s*([A-Za-z0-9_]+)\s*=') {
                $key = $Matches[1]
                $matched = $null
                foreach ($dk in $desiredBots.Keys) {
                    if ($dk -ieq $key) { $matched = $dk; break }
                }
                if ($matched) {
                    $out.Add("$matched=$($desiredBots[$matched])")
                    $seenKeys[$matched] = $true
                    continue
                }
            }
            $out.Add($line)
        }
        if ($inBots) {
            foreach ($k in $desiredBots.Keys) {
                if (-not $seenKeys.ContainsKey($k)) { $out.Add("$k=$($desiredBots[$k])") }
            }
        }
        if (-not $seenBotsSection) {
            $out.Add('')
            $out.Add('[Bots]')
            foreach ($k in $desiredBots.Keys) { $out.Add("$k=$($desiredBots[$k])") }
        }
        [System.IO.File]::WriteAllLines($cfgDst, $out, $utf8NoBom)
        Write-Host "[3/5] 已安全同步 config.txt [Bots] (Count=$BotCount，原有账号配置原样保留)" -ForegroundColor Green
    }
}

# 4. PROFSAVE_profile graphics-only patch
$profPath = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Battlefield 1\settings\PROFSAVE_profile'
if ($SkipProfSave) {
    Write-Host '[4/5] 已指定 -SkipProfSave，跳过 PROFSAVE_profile 画质补丁。' -ForegroundColor Yellow
} elseif (-not (Test-Path -LiteralPath $profPath)) {
    Write-Host "[4/5] 提示：尚未找到 $profPath（需先启动过一次战地 1 生成配置，稍后可再次应用）。" -ForegroundColor Yellow
} elseif ($DryRun) {
    Write-Host "[DryRun] 将仅更新 $profPath 的 25 项 DX11 画质参数（保留分辨率/FOV/键位）" -ForegroundColor Cyan
} else {
    $profJson = Get-Content -LiteralPath (Join-Path $configsDir 'prof_save_graphics.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $overrideMap = [ordered]@{}
    foreach ($prop in $profJson.PSObject.Properties) {
        $overrideMap[$prop.Name] = [string]$prop.Value
    }
    $bakFile = "$profPath.bak_emperor"
    if (-not (Test-Path -LiteralPath $bakFile)) {
        Copy-Item -LiteralPath $profPath -Destination $bakFile -Force
    }
    $profLines = [System.IO.File]::ReadAllLines($profPath, $utf8NoBom)
    $updated = New-Object System.Collections.Generic.List[string]
    $seenProfKeys = @{}
    foreach ($pl in $profLines) {
        if ($pl -match '^(GstRender\.[A-Za-z0-9_]+)\s+(.+)$') {
            $gk = $Matches[1]
            if ($overrideMap.Contains($gk)) {
                $updated.Add("$gk $($overrideMap[$gk])")
                $seenProfKeys[$gk] = $true
                continue
            }
        }
        $updated.Add($pl)
    }
    foreach ($gk in $overrideMap.Keys) {
        if (-not $seenProfKeys.ContainsKey($gk)) {
            $updated.Add("$gk $($overrideMap[$gk])")
        }
    }
    [System.IO.File]::WriteAllLines($profPath, $updated, $utf8NoBom)
    Write-Host '[4/5] 已更新 PROFSAVE_profile DX11 社区平衡画质（分辨率/FOV/按键未改动）' -ForegroundColor Green
}

# 5. ReShade 6.8.0 + REST + NiceGuy Shaders
if ($SkipReShade) {
    Write-Host '[5/5] 已指定 -SkipReShade，跳过 ReShade 安装。' -ForegroundColor Yellow
} else {
    $payloadReshade = Join-Path $repoRoot 'payload\reshade'
    if ($DryRun) {
        $hasPayload = Test-Path -LiteralPath (Join-Path $payloadReshade 'dxgi.dll')
        Write-Host "[DryRun] ReShade 部署 (内置 payload=$hasPayload): ReShade.ini + ReShadePreset.ini -> $GameDir" -ForegroundColor Cyan
    } else {
        $hasBundledDxgi = Test-Path -LiteralPath (Join-Path $payloadReshade 'dxgi.dll')
        if ($hasBundledDxgi) {
            Copy-Item -LiteralPath (Join-Path $payloadReshade 'dxgi.dll') -Destination (Join-Path $GameDir 'dxgi.dll') -Force
        } elseif (-not (Test-Path -LiteralPath (Join-Path $GameDir 'dxgi.dll'))) {
            Write-Host '  提示：当前为纯脚本仓库且游戏目录尚无 dxgi.dll，如需内置 ReShade 请下载 GitHub Release 整合包。' -ForegroundColor Yellow
        }
        $restFile = Join-Path $payloadReshade 'ReshadeEffectShaderToggler.addon64'
        if (Test-Path -LiteralPath $restFile) {
            Copy-Item -LiteralPath $restFile -Destination (Join-Path $GameDir 'ReshadeEffectShaderToggler.addon64') -Force
        }
        $shadersSrc = Join-Path $payloadReshade 'reshade-shaders'
        if (Test-Path -LiteralPath $shadersSrc) {
            $shadersDst = Join-Path $GameDir 'reshade-shaders'
            if (-not (Test-Path -LiteralPath $shadersDst)) { New-Item -ItemType Directory -Path $shadersDst -Force | Out-Null }
            Copy-Item -LiteralPath (Join-Path $shadersSrc '*') -Destination $shadersDst -Recurse -Force
        }
        $rsIni = Join-Path $GameDir 'ReShade.ini'
        $rsPreset = Join-Path $GameDir 'ReShadePreset.ini'
        Copy-Item -LiteralPath (Join-Path $configsDir 'ReShade.ini') -Destination $rsIni -Force
        Copy-Item -LiteralPath (Join-Path $configsDir 'ReShadePreset.ini') -Destination $rsPreset -Force
        foreach ($aclFile in @($rsIni, $rsPreset)) {
            try { & icacls.exe $aclFile /grant '*S-1-5-32-545:(M)' 2>&1 | Out-Null } catch {}
        }
        Write-Host '[5/5] 已部署 ReShade 6.8.0 + NiceGuy 光影预设与写入权限修复' -ForegroundColor Green
    }
}

exit 0
