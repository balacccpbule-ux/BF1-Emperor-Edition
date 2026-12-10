param(
    [string]$RuntimeDir,
    [string]$GameDir,
    [string]$SteamDir,
    [string]$AccountId,
    [string]$TestVdfPath,
    [switch]$NoRestart,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$vdfCs = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public class Bf1EmperorVdfEntry {
    public string Key;
    public byte Type; // 0=map, 1=string, 2=uint32
    public string StrVal;
    public uint UintVal;
    public List<Bf1EmperorVdfEntry> MapVal;
}

public static class Bf1EmperorVdf {
    private static readonly Encoding Utf8 = new UTF8Encoding(false);

    public static uint ComputeAppIdU32(string exe, string appName) {
        byte[] data = Utf8.GetBytes((exe ?? "") + (appName ?? ""));
        uint crc = 0xFFFFFFFFu;
        for (int i = 0; i < data.Length; i++) {
            crc ^= data[i];
            for (int b = 0; b < 8; b++) {
                if ((crc & 1u) != 0) crc = (crc >> 1) ^ 0xEDB88320u;
                else crc >>= 1;
            }
        }
        crc = ~crc;
        return crc | 0x80000000u;
    }

    public static ulong ComputeLongAppId(uint appIdU32) {
        return (((ulong)appIdU32) << 32) | 0x02000000UL;
    }

    private static string ReadCStr(byte[] buf, ref int pos) {
        int end = pos;
        while (end < buf.Length && buf[end] != 0) end++;
        string s = Utf8.GetString(buf, pos, end - pos);
        pos = (end < buf.Length) ? end + 1 : end;
        return s;
    }

    public static List<Bf1EmperorVdfEntry> ParseMap(byte[] buf, ref int pos) {
        var list = new List<Bf1EmperorVdfEntry>();
        while (pos < buf.Length) {
            byte t = buf[pos++];
            if (t == 8) return list;
            string key = ReadCStr(buf, ref pos);
            var item = new Bf1EmperorVdfEntry { Key = key, Type = t };
            if (t == 0) {
                item.MapVal = ParseMap(buf, ref pos);
            } else if (t == 1) {
                item.StrVal = ReadCStr(buf, ref pos);
            } else if (t == 2) {
                if (pos + 4 > buf.Length) throw new InvalidDataException("Truncated uint32 in VDF");
                item.UintVal = BitConverter.ToUInt32(buf, pos);
                pos += 4;
            } else {
                throw new InvalidDataException("Unknown VDF entry type: " + t);
            }
            list.Add(item);
        }
        return list;
    }

    private static void WriteCStr(BinaryWriter bw, string s) {
        byte[] bytes = Utf8.GetBytes(s ?? "");
        bw.Write(bytes);
        bw.Write((byte)0);
    }

    private static void WriteMapEntries(BinaryWriter bw, List<Bf1EmperorVdfEntry> entries) {
        foreach (var e in entries) {
            bw.Write(e.Type);
            WriteCStr(bw, e.Key);
            if (e.Type == 0) {
                WriteMapEntries(bw, e.MapVal ?? new List<Bf1EmperorVdfEntry>());
                bw.Write((byte)8);
            } else if (e.Type == 1) {
                WriteCStr(bw, e.StrVal ?? "");
            } else if (e.Type == 2) {
                bw.Write(e.UintVal);
            }
        }
    }

    private static string GetStr(List<Bf1EmperorVdfEntry> map, string key) {
        foreach (var e in map) {
            if (e.Type == 1 && string.Equals(e.Key, key, StringComparison.OrdinalIgnoreCase)) return e.StrVal ?? "";
        }
        return "";
    }

    private static List<Bf1EmperorVdfEntry> GetMap(List<Bf1EmperorVdfEntry> map, string key) {
        foreach (var e in map) {
            if (e.Type == 0 && string.Equals(e.Key, key, StringComparison.OrdinalIgnoreCase)) return e.MapVal;
        }
        return null;
    }

    private static List<Bf1EmperorVdfEntry> BuildShortcutMap(
        uint appIdU32, string appName, string exe, string startDir, string icon, string launchOpts,
        List<Bf1EmperorVdfEntry> existingTags) {
        var m = new List<Bf1EmperorVdfEntry> {
            new Bf1EmperorVdfEntry { Key = "appid", Type = 2, UintVal = appIdU32 },
            new Bf1EmperorVdfEntry { Key = "AppName", Type = 1, StrVal = appName },
            new Bf1EmperorVdfEntry { Key = "Exe", Type = 1, StrVal = exe },
            new Bf1EmperorVdfEntry { Key = "StartDir", Type = 1, StrVal = startDir },
            new Bf1EmperorVdfEntry { Key = "icon", Type = 1, StrVal = icon },
            new Bf1EmperorVdfEntry { Key = "ShortcutPath", Type = 1, StrVal = "" },
            new Bf1EmperorVdfEntry { Key = "LaunchOptions", Type = 1, StrVal = launchOpts },
            new Bf1EmperorVdfEntry { Key = "IsHidden", Type = 2, UintVal = 0 },
            new Bf1EmperorVdfEntry { Key = "AllowDesktopConfig", Type = 2, UintVal = 1 },
            new Bf1EmperorVdfEntry { Key = "AllowOverlay", Type = 2, UintVal = 1 },
            new Bf1EmperorVdfEntry { Key = "OpenVR", Type = 2, UintVal = 0 },
            new Bf1EmperorVdfEntry { Key = "Devkit", Type = 2, UintVal = 0 },
            new Bf1EmperorVdfEntry { Key = "DevkitGameID", Type = 1, StrVal = "" },
            new Bf1EmperorVdfEntry { Key = "DevkitOverrideAppID", Type = 2, UintVal = 0 },
            new Bf1EmperorVdfEntry { Key = "LastPlayTime", Type = 2, UintVal = 0 },
            new Bf1EmperorVdfEntry { Key = "FlatpakAppID", Type = 1, StrVal = "" },
            new Bf1EmperorVdfEntry { Key = "tags", Type = 0, MapVal = existingTags ?? new List<Bf1EmperorVdfEntry>() }
        };
        return m;
    }

    public static string UpsertShortcut(
        string vdfPath, string appName, string exe, string startDir, string icon, string launchOpts) {
        List<Bf1EmperorVdfEntry> shortcuts = new List<Bf1EmperorVdfEntry>();
        if (File.Exists(vdfPath)) {
            byte[] existing = File.ReadAllBytes(vdfPath);
            if (existing.Length > 0) {
                int pos = 0;
                var root = ParseMap(existing, ref pos);
                var scMap = GetMap(root, "shortcuts");
                if (scMap != null) shortcuts = scMap;
            }
        }

        uint appIdU32 = ComputeAppIdU32(exe, appName);
        ulong longAppId = ComputeLongAppId(appIdU32);

        int replaceIdx = -1;
        List<Bf1EmperorVdfEntry> preservedTags = null;
        for (int i = 0; i < shortcuts.Count; i++) {
            var item = shortcuts[i];
            if (item.Type != 0 || item.MapVal == null) continue;
            string name = GetStr(item.MapVal, "AppName");
            string opts = GetStr(item.MapVal, "LaunchOptions");
            if (opts.IndexOf("bf1_steam_launch.ps1", StringComparison.OrdinalIgnoreCase) >= 0 ||
                name.IndexOf("\u6218\u5730", StringComparison.OrdinalIgnoreCase) >= 0 ||
                name.IndexOf("BF1", StringComparison.OrdinalIgnoreCase) >= 0) {
                replaceIdx = i;
                preservedTags = GetMap(item.MapVal, "tags");
                break;
            }
        }

        var updatedMap = BuildShortcutMap(appIdU32, appName, exe, startDir, icon, launchOpts, preservedTags);
        if (replaceIdx >= 0) {
            shortcuts[replaceIdx].MapVal = updatedMap;
        } else {
            shortcuts.Add(new Bf1EmperorVdfEntry {
                Key = shortcuts.Count.ToString(),
                Type = 0,
                MapVal = updatedMap
            });
        }

        // Re-index cleanly 0..N-1
        for (int i = 0; i < shortcuts.Count; i++) {
            shortcuts[i].Key = i.ToString();
        }

        var rootOut = new List<Bf1EmperorVdfEntry> {
            new Bf1EmperorVdfEntry { Key = "shortcuts", Type = 0, MapVal = shortcuts }
        };

        using (var ms = new MemoryStream())
        using (var bw = new BinaryWriter(ms, Utf8)) {
            WriteMapEntries(bw, rootOut);
            bw.Write((byte)8);
            bw.Flush();
            byte[] outBytes = ms.ToArray();

            // Round-trip sanity check
            int verifyPos = 0;
            var verifyRoot = ParseMap(outBytes, ref verifyPos);
            if (verifyPos != outBytes.Length || GetMap(verifyRoot, "shortcuts") == null) {
                throw new InvalidOperationException("VDF round-trip verification failed");
            }

            string dir = Path.GetDirectoryName(vdfPath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
            File.WriteAllBytes(vdfPath, outBytes);
        }

        return appIdU32 + "|" + longAppId + "|" + shortcuts.Count;
    }
}
'@
Add-Type -TypeDefinition $vdfCs -ErrorAction SilentlyContinue

$rt = Get-DefaultRuntimeDir -Override $RuntimeDir
$appName = ([string][char]0x6218) + ([string][char]0x5730) + ([string][char]0x2122) + '1 (' + ([string][char]0x5E1D) + ([string][char]0x7687) + ([string][char]0x7248) + ')'
$exe = '"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"'
$expectedU32 = [Bf1EmperorVdf]::ComputeAppIdU32($exe, $appName)
$expectedU64 = [Bf1EmperorVdf]::ComputeLongAppId($expectedU32)

if (-not [string]::IsNullOrWhiteSpace($TestVdfPath)) {
    if ([string]::IsNullOrWhiteSpace($GameDir)) { $GameDir = 'Q:\SteamLibrary\steamapps\common\Battlefield 1' }
    $startDir = '"' + $rt.TrimEnd('\') + '\"'
    $icon = Join-Path $GameDir 'BF1OFFLINE.exe'
    $launchOpts = "-WindowStyle Hidden -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $rt 'bf1_steam_launch.ps1')`""
    $res = [Bf1EmperorVdf]::UpsertShortcut($TestVdfPath, $appName, $exe, $startDir, $icon, $launchOpts)
    Write-Host "TEST_VDF_OK=$res"
    exit 0
}

if ([string]::IsNullOrWhiteSpace($GameDir)) {
    $GameDir = Find-Battlefield1Dir -RuntimeDir $rt
}
if ([string]::IsNullOrWhiteSpace($SteamDir)) {
    $SteamDir = Find-SteamDir -RuntimeDir $rt
}
if ([string]::IsNullOrWhiteSpace($SteamDir)) {
    Write-Host '错误：未检测到 Steam 安装目录，请通过 -SteamDir 指定。' -ForegroundColor Red
    exit 1
}
$AccountId = Find-SteamAccountId -SteamDir $SteamDir -Override $AccountId
if ([string]::IsNullOrWhiteSpace($AccountId)) {
    Write-Host '错误：未在 Steam userdata 下找到活跃账号目录，请先登录一次 Steam。' -ForegroundColor Red
    exit 1
}

$vdfPath = Join-Path $SteamDir "userdata\$AccountId\config\shortcuts.vdf"
$gridDir = Join-Path $SteamDir "userdata\$AccountId\config\grid"
$shimPath = Join-Path $rt 'bf1_steam_launch.ps1'
$startDir = '"' + $rt.TrimEnd('\') + '\"'
$icon = if ($GameDir) { Join-Path $GameDir 'BF1OFFLINE.exe' } else { '' }
$launchOpts = "-WindowStyle Hidden -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$shimPath`""

if ($DryRun) {
    Write-Host "[DryRun] AppName=$appName appid=$expectedU32 longAppId=$expectedU64" -ForegroundColor Cyan
    Write-Host "[DryRun] Target shortcuts.vdf=$vdfPath (StartDir=$startDir)" -ForegroundColor Cyan
    exit 0
}

Write-Host "=== 绑定 Steam 状态「$appName」 ===" -ForegroundColor Cyan

$runningBf1 = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
if ($runningBf1.Count -gt 0 -and -not $NoRestart) {
    Write-Host "检测到 BF1OFFLINE.exe 正在运行 (PID $($runningBf1[0].Id))，请先退出游戏后再更新 Steam 快捷方式。" -ForegroundColor Red
    exit 2
}

$steamWasRunning = $false
if (-not $NoRestart -and @(Get-Process -Name 'steam' -ErrorAction SilentlyContinue).Count -gt 0) {
    $steamWasRunning = $true
    Write-Host '正在优雅退出 Steam 客户端以写入 shortcuts.vdf...' -ForegroundColor Yellow
    & (Join-Path $SteamDir 'Steam.exe') -shutdown
    $exited = $false
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 1
        if (@(Get-Process -Name 'steam' -ErrorAction SilentlyContinue).Count -eq 0) {
            $exited = $true
            break
        }
    }
    if (-not $exited) {
        Write-Host '等待 Steam 退出超时，请手动完全退出 Steam 后重试。' -ForegroundColor Red
        exit 2
    }
}

$bakPath = "$vdfPath.bak_emperor"
if ((Test-Path -LiteralPath $vdfPath) -and -not (Test-Path -LiteralPath $bakPath)) {
    Copy-Item -LiteralPath $vdfPath -Destination $bakPath -Force
}

$upsertRes = [Bf1EmperorVdf]::UpsertShortcut($vdfPath, $appName, $exe, $startDir, $icon, $launchOpts)
$parts = $upsertRes -split '\|'
$appIdU32 = $parts[0]
$longAppId = $parts[1]
$entryCount = $parts[2]
Write-Host "  [VDF] 已安全写入 shortcuts.vdf（保留原有快捷方式，当前共 $entryCount 项，AppID=$appIdU32）" -ForegroundColor Green

# Copy official BF1 1238840 artwork if present locally
$libArt = Join-Path $SteamDir 'appcache\librarycache\1238840'
if (Test-Path -LiteralPath $libArt) {
    if (-not (Test-Path -LiteralPath $gridDir)) { New-Item -ItemType Directory -Path $gridDir -Force | Out-Null }
    $artMap = @{
        'header.jpg'          = "$appIdU32.jpg"
        'library_600x900.jpg' = "${appIdU32}p.jpg"
        'library_hero.jpg'    = "${appIdU32}_hero.jpg"
        'logo.png'            = "${appIdU32}_logo.png"
    }
    foreach ($srcName in $artMap.Keys) {
        $srcFile = Join-Path $libArt $srcName
        if (Test-Path -LiteralPath $srcFile) {
            Copy-Item -LiteralPath $srcFile -Destination (Join-Path $gridDir $artMap[$srcName]) -Force
        }
    }
    Write-Host '  [封面] 已绑定 战地 1 官方网格图与徽标。' -ForegroundColor Green
}

# Persist to runtime state.json
$stObj = Read-EmperorState -RuntimeDir $rt
$stHash = [ordered]@{}
if ($stObj) {
    foreach ($p in $stObj.PSObject.Properties) { $stHash[$p.Name] = $p.Value }
}
if ($GameDir) { $stHash['gameDir'] = $GameDir }
$stHash['runtimeDir'] = $rt
$stHash['steamDir'] = $SteamDir
$stHash['steamAccountId'] = $AccountId
$stHash['steamAppIdU32'] = [string]$appIdU32
$stHash['steamRunGameId'] = [string]$longAppId
Save-EmperorState -RuntimeDir $rt -State $stHash

if (-not $NoRestart -and ($steamWasRunning -or (Test-Path -LiteralPath (Join-Path $SteamDir 'Steam.exe')))) {
    Write-Host '正在重新启动 Steam 客户端...' -ForegroundColor Cyan
    $steamExe = Join-Path $SteamDir 'Steam.exe'
    try {
        $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = "`"$steamExe`" -silent" }
        if ($null -eq $r -or $r.ReturnValue -ne 0) {
            Start-Process -FilePath $steamExe -ArgumentList '-silent'
        }
    } catch {
        Start-Process -FilePath $steamExe -ArgumentList '-silent'
    }
    Start-Sleep -Seconds 3
}

Write-Host "Steam 状态绑定完成：$appName (rungameid/$longAppId)" -ForegroundColor Green
exit 0
