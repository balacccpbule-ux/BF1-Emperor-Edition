# BF1OFFLINE starts a short-lived bootstrap process before the real client.
# Keep weapon restrictions persistent so that both processes see the same rules.
function Get-EmperorWeaponProfile {
    param([Parameter(Mandatory)][string]$GameDir,[switch]$Pending)
    $root = Join-Path $GameDir 'ModData\Emperor'
    if ($Pending) { $root += '.pending' }
    $manifestPath = Join-Path $root 'emperor-weapons.json'
    if (![IO.File]::Exists($manifestPath)) { return }
    if (![IO.File]::Exists((Join-Path $root 'Data\layout.toc'))) {
        throw '帝皇版武器资源缺少 Data 链接，请检查游戏路径。'
    }
    $entries = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($entries.Count -lt 1) { throw '武器校验清单为空。' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($entry in $entries) {
            $base = if ($entry.game) { $GameDir } else { $root }
            $fullPath = [IO.Path]::GetFullPath((Join-Path $base $entry.file))
            if (!$fullPath.StartsWith($base.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw '武器清单路径错误。' }
            $stream = [IO.File]::OpenRead($fullPath)
            try { $digest = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') }
            finally { $stream.Dispose() }
            if ($digest -ne $entry.hash) { throw "武器资源与当前游戏不匹配，请检查 $($entry.file)" }
        }
    } finally { $sha.Dispose() }
    return 'Emperor'
}

function Merge-EmperorWeaponRules {
    param([Parameter(Mandatory)][string]$Text, [string]$Previous = '', [switch]$Expanded)
    $weapons = @(
        'U_ParabellumLMG','U_ParabellumLMG_Wep_Suppression',
        'U_WinchesterM1907','U_WinchesterM1907_Wep_Auto','U_WinchesterM1907_Wep_Trench','U_WinchesterM1907_Wep_Emag',
        'U_MaximSMG','U_MaximSMG_Wep_Accuracy','U_FrommerStop'
    )
    if ($Expanded) {
        $weapons += @(
        'U_BrowningA5_Wep_LowRecoil','U_BrowningA5_Wep_Choke','U_BrowningA5_Wep_ExtensionTube',
        'U_M1919Thompson','U_M1919Thompson_Wep_Trench','U_M1919Thompson_Wep_Stability',
        'U_MauserSL1916_Wep_Scope','U_FedorovAvtomat_Wep_Trench','U_FedorovAvtomat_Wep_Range','U_FedorovDegtyarev',
        'U_BrowningM1917_Wep_Suppression','U_SpringfieldM1903_Wep_LongRange',
        'U_MartiniHenry','U_MartiniHenry_Wep_LongRange',
        'U_MaximMG0815','U_VillarPerosa','U_FlameThrower','U_TankGewehr'
        )
    }
    $rules = '(?im)^[ \t]*\[rules\][ \t]*\r?\n'
    $ban = '(?im)^[ \t]*banned_weapons[ \t]*=([^;#\r\n]*)'
    $ids = @()
    foreach ($source in @($Previous,$Text)) {
        if (!$source) { continue }
        $sections = [regex]::Matches($source,$rules)
        if ($sections.Count -ne 1) { throw 'bf1bot_tweaks.ini 需要唯一的 [rules] 配置段。' }
        $pos = $sections[0].Index + $sections[0].Length
        $section = ($source.Substring($pos) -split '(?m)^[ \t]*\[',2)[0]
        $old = [regex]::Matches($section,$ban)
        if ($old.Count -gt 1) { throw '检测到重复的 banned_weapons，未覆盖。' }
        if ($old.Count) {
            foreach ($id in $old[0].Groups[1].Value.Split(',')) {
                if ($id.Trim() -and $ids -notcontains $id.Trim()) { $ids += $id.Trim() }
            }
        }
    }
    foreach ($id in $weapons) { if ($ids -notcontains $id) { $ids += $id } }
    $list = $ids -join ','
    if ($ids.Count -gt 256 -or [Text.Encoding]::UTF8.GetByteCount($list) -gt 1023) { throw '禁枪列表过长，未写入。' }
    if ($old.Count) {
        $field = $old[0].Groups[1]
        $value = $list + [regex]::Match($field.Value,'[ \t]*$').Value
        return $Text.Remove($pos+$field.Index,$field.Length).Insert($pos+$field.Index,$value)
    }
    $eol = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    return $Text.Insert($pos,"banned_weapons=$list$eol")
}

function Sync-EmperorWeaponRules {
    param([Parameter(Mandatory)][string]$GameDir, [switch]$DryRun, [switch]$Expanded)
    $path = Join-Path $GameDir 'bf1bot_tweaks.ini'
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $before = $encoding.GetString([IO.File]::ReadAllBytes($path))
    $expandedRules = $Expanded -or [IO.File]::Exists((Join-Path $GameDir 'ModData\Emperor\arsenal-208.json'))
    $after = Merge-EmperorWeaponRules -Text $before -Expanded:$expandedRules
    if ($before -ceq $after -or $DryRun) { return }
    $temp = $path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllBytes($temp,$encoding.GetBytes($after))
        if ($encoding.GetString([IO.File]::ReadAllBytes($path)) -cne $before) { throw 'AI 配置已被其他程序更新，请重新启动。' }
        [IO.File]::Replace($temp,$path,"$path.before_weapons.bak")
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

# Called only before a new offline session. Never swap resources under a running game.
function Install-EmperorPendingUpdate {
    param([Parameter(Mandatory)][string]$GameDir,[Parameter(Mandatory)][string]$RuntimeDir,[switch]$DryRun)
    $root = Join-Path $GameDir 'ModData'
    $pending = Join-Path $root 'Emperor.pending'
    if (![IO.Directory]::Exists($pending)) { return }
    $current = Join-Path $root 'Emperor'
    $backup = Join-Path $root 'Emperor.backup-207'
    $dll = Join-Path $RuntimeDir 'EmperorAI\bf1_emperor_ai.dll'
    $oldHash = '61928E77593CF028D5AA1B142041D6453AB5ECC43E4AB19CDC51EEB58FDC21E0'
    $newHash = '4CE464E477B504F2F9D9A6F48F44800656846BE54016883FFEFC8F2940B1EBDF'
    $next = "$dll.pending"
    $old = "$dll.backup-105"
    $check = Get-EmperorWeaponProfile -GameDir $GameDir -Pending
    if (!$check) { throw '待更新的武器文件缺失。' }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $currentHash = [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($dll))).Replace('-','')
        if ($currentHash -ne $newHash) {
            if ($currentHash -ne $oldHash -or [IO.File]::Exists($old)) { throw '帝皇 AI 已经发生变化，请核对更新包。' }
            $nextHash = [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($next))).Replace('-','')
            if ($nextHash -ne $newHash) { throw '医疗救援更新校验失败。' }
        }
    } finally { $sha.Dispose() }
    Sync-EmperorWeaponRules -GameDir $GameDir -DryRun -Expanded
    if ($DryRun) { return }
    if (Get-Process -Name BF1OFFLINE -ErrorAction SilentlyContinue) { throw '请等本局游戏完全退出再启动。' }
    if ([IO.Directory]::Exists($current)) {
        if ([IO.Directory]::Exists($backup)) { throw '已有同名武器备份，保留原文件。' }
        [IO.Directory]::Move($current,$backup)
    } elseif (![IO.Directory]::Exists($backup)) {
        throw '未找到原版武器目录或备份。'
    }
    try {
        if ($currentHash -ne $newHash) { [IO.File]::Replace($next,$dll,$old) }
        [IO.Directory]::Move($pending,$current)
    } catch {
        if (![IO.Directory]::Exists($current)) { [IO.Directory]::Move($backup,$current) }
        if ($currentHash -ne $newHash -and [IO.File]::Exists($old) -and ![IO.File]::Exists($next)) {
            [IO.File]::Replace($old,$dll,$next)
        }
        throw
    }
    Write-Host '帝皇版已更新至 2.0.8，原武器和医疗 AI 已备份。' -ForegroundColor Green
}
