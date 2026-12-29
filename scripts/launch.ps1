param(
    [switch]$DryRun,
    [switch]$Original,
    [switch]$SteamWait,
    [switch]$NoSteam,
    [string]$RuntimeDir,
    [string]$GameDir
)

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $OutputEncoding = [System.Text.UTF8Encoding]::new($false)
} catch {}

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'weapon_profile.ps1')

function Start-EaDesktopDetached {
    param(
        [Parameter(Mandatory = $true)][string]$ExePath,
        [switch]$InsideSteam
    )
    if (-not (Test-Path -LiteralPath $ExePath)) { return $false }
    $workDir = Split-Path -Path $ExePath -Parent
    try {
        if (-not ('Bf1EmperorExplorerLauncher' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Reflection;
using System.Runtime.InteropServices;

public static class Bf1EmperorExplorerLauncher {
    [ComImport, Guid("9BA05972-F6A8-11CF-A442-00A0C90A8F39")]
    class ShellWindows {}

    [ComImport, Guid("85CB6900-4D95-11CF-960C-0080C7F4EE85"), InterfaceType(ComInterfaceType.InterfaceIsDual)]
    interface IShellWindows {
        int Count { get; }
        [return: MarshalAs(UnmanagedType.IDispatch)] object Item(object index);
        [return: MarshalAs(UnmanagedType.IUnknown)] object _NewEnum();
        void Register([MarshalAs(UnmanagedType.IDispatch)] object pid, int hwnd, int swClass, out int plCookie);
        void RegisterPending(int lThreadId, ref object pvarloc, ref object pvarlocRoot, int swClass, out int plCookie);
        void Revoke(int lCookie);
        void OnNavigate(int lCookie, ref object pvarLoc);
        void OnActivated(int lCookie, bool fActive);
        [return: MarshalAs(UnmanagedType.IDispatch)] object FindWindowSW(ref object pvarLoc, ref object pvarLocRoot, int swClass, out int phwnd, int swfwOptions);
    }

    [ComImport, Guid("6D5140C1-7436-11CE-8034-00AA006009FA"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IServiceProvider {
        void QueryService(ref Guid guidService, ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object ppvObject);
    }

    [ComImport, Guid("000214E2-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellBrowser {
        void _0(); void _1(); void _2(); void _3(); void _4(); void _5();
        void _6(); void _7(); void _8(); void _9(); void _10(); void _11();
        void QueryActiveShellView([MarshalAs(UnmanagedType.IUnknown)] out object ppshv);
    }

    [ComImport, Guid("000214E3-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellView {
        void _0(); void _1(); void _2(); void _3(); void _4(); void _5();
        void _6(); void _7(); void _8(); void _9(); void _10(); void _11();
        void GetItemObject(uint uItem, ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object ppv);
    }

    public static void Launch(string filePath, string workDir, int showCmd) {
        var sw = (IShellWindows)new ShellWindows();
        object loc = Type.Missing, root = Type.Missing;
        int hwnd;
        object disp = sw.FindWindowSW(ref loc, ref root, 8, out hwnd, 1);
        var sp = (IServiceProvider)disp;
        Guid sidTop = new Guid("4C96BE40-915C-11CF-99D3-00AA004AE837");
        Guid iidBrowser = typeof(IShellBrowser).GUID;
        object browserObj;
        sp.QueryService(ref sidTop, ref iidBrowser, out browserObj);
        var browser = (IShellBrowser)browserObj;
        object viewObj;
        browser.QueryActiveShellView(out viewObj);
        var view = (IShellView)viewObj;
        Guid iidDisp = new Guid("00020400-0000-0000-C000-000000000046");
        object bgObj;
        view.GetItemObject(0, ref iidDisp, out bgObj);
        object app = bgObj.GetType().InvokeMember("Application", BindingFlags.GetProperty, null, bgObj, null);
        app.GetType().InvokeMember("ShellExecute", BindingFlags.InvokeMethod, null, app, new object[] { filePath, "", workDir, "open", showCmd });
    }
}
'@ -ErrorAction Stop
        }
        [Bf1EmperorExplorerLauncher]::Launch($ExePath, $workDir, 7)
        return $true
    } catch {
        if (-not $InsideSteam) {
            Start-Process -FilePath $ExePath -WorkingDirectory $workDir -WindowStyle Minimized
            return $true
        }
        Write-Host "警告：未能通过 Explorer 脱离进程树启动 EA App ($($_.Exception.Message))，为避免 Steam 卡「正在运行」，已跳过在 Steam 子进程内拉起。" -ForegroundColor Yellow
        return $false
    }
}

$eaDesktopExe = 'C:\Program Files\Electronic Arts\EA Desktop\EA Desktop\EADesktop.exe'

$rt = Get-DefaultRuntimeDir -Override $RuntimeDir
$st = Read-EmperorState -RuntimeDir $rt
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    $GameDir = Find-Battlefield1Dir -RuntimeDir $rt
}
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    Write-Host '错误：未找到战地 1 游戏目录，请先运行「一键安装并启动.bat」。' -ForegroundColor Red
    exit 1
}

$gameExe = Join-Path $GameDir 'BF1OFFLINE.exe'
$dinputDll = Join-Path $GameDir 'dinput8.dll'
$botDll = Join-Path $GameDir 'bf1bot.dll'
$aiInjector = Join-Path $rt 'inject_enhanced_ai.ps1'
if (-not (Test-Path -LiteralPath $aiInjector)) {
    $aiInjector = Join-Path $PSScriptRoot 'inject_enhanced_ai.ps1'
}

$appDisplay = ([string][char]0x6218) + ([string][char]0x5730) + ([string][char]0x2122) + '1 (' + ([string][char]0x5E1D) + ([string][char]0x7687) + ([string][char]0x7248) + ')'
Write-Host "=== $appDisplay 一键启动 ===" -ForegroundColor Cyan

if (Test-IsLowIntegrity) {
    Write-Host '警告：当前终端处于 Windows 低完整性级别 (Low Integrity)，建议通过正常资源管理器双击启动。' -ForegroundColor Yellow
}

$missing = @()
foreach ($f in @($gameExe, $dinputDll, $botDll)) {
    if (-not (Test-Path -LiteralPath $f)) { $missing += $f }
}
if ($missing.Count -gt 0) {
    Write-Host '错误：以下核心离线文件缺失，请先运行「一键安装并启动.bat」：' -ForegroundColor Red
    $missing | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
Write-Host '[1/4] 游戏与 AI 补丁核心文件校验通过。' -ForegroundColor Green

$credStatus = Get-ConfigCredentialsStatus -GameDir $GameDir
if ($credStatus -ne 'CONFIGURED') {
    Write-Host "警告：$GameDir\config.txt 中尚未填写有效的 EA_email / EA_password。" -ForegroundColor Yellow
}

$running = @(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue)
$alreadyRunning = $running.Count -gt 0
if ($alreadyRunning -and -not $SteamWait) {
    $proc = $running[0]
    if ($DryRun) {
        Write-Host "[DryRun] 检测到 BF1OFFLINE 已在运行 (PID $($proc.Id))，正常启动时将置顶窗口。" -ForegroundColor Yellow
    } else {
        Write-Host "检测到 BF1OFFLINE 已在运行 (PID $($proc.Id))，正在尝试切回游戏窗口..." -ForegroundColor Yellow
        if ($proc.MainWindowHandle -ne [IntPtr]::Zero) {
            $win32Type = 'using System; using System.Runtime.InteropServices; public static class Bf1EmperorFocus { [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow); [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd); }'
            Add-Type -TypeDefinition $win32Type -ErrorAction SilentlyContinue
            try {
                if ([Bf1EmperorFocus]::IsIconic($proc.MainWindowHandle)) {
                    [void][Bf1EmperorFocus]::ShowWindowAsync($proc.MainWindowHandle, 9)
                } else {
                    [void][Bf1EmperorFocus]::ShowWindowAsync($proc.MainWindowHandle, 5)
                }
                [void][Bf1EmperorFocus]::SetForegroundWindow($proc.MainWindowHandle)
            } catch {}
        }
        Start-Sleep -Milliseconds 1200
        exit 0
    }
} elseif (-not $alreadyRunning) {
    Write-Host '[2/4] 未检测到重复游戏进程。' -ForegroundColor Green
} else {
    Write-Host "[2/4] 检测到 BF1OFFLINE 已在运行 (PID $($running[0].Id))，-SteamWait 将继续守护游戏进程。" -ForegroundColor Yellow
}

$weaponProfile = $null
if (-not $Original -and -not $alreadyRunning) {
    Install-EmperorPendingUpdate -GameDir $GameDir -RuntimeDir $rt -DryRun:$DryRun
    $weaponProfile = Get-EmperorWeaponProfile -GameDir $GameDir
    if ($weaponProfile) {
        Sync-EmperorWeaponRules -GameDir $GameDir -DryRun:$DryRun
        Write-Host "帝皇版离线武器已就绪，ModData/$weaponProfile" -ForegroundColor Green
    }
}

# Steam mode
if (-not $SteamWait -and -not $NoSteam -and -not $Original) {
    $steamProc = @(Get-Process -Name 'steam' -ErrorAction SilentlyContinue)
    if ($steamProc.Count -gt 0) {
        $steamDir = if ($st -and $st.steamDir) { [string]$st.steamDir } else { Find-SteamDir -RuntimeDir $rt }
        $acctId = if ($st -and $st.steamAccountId) { [string]$st.steamAccountId } else { Find-SteamAccountId -SteamDir $steamDir }
        $runGameId = if ($st -and $st.steamRunGameId) { [string]$st.steamRunGameId } else { $null }

        $vdfSynced = $false
        if ($steamDir -and $acctId) {
            $vdfPath = Join-Path $steamDir "userdata\$acctId\config\shortcuts.vdf"
            if (Test-Path -LiteralPath $vdfPath) {
                $targetBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($appDisplay)
                $vdfBytes = [System.IO.File]::ReadAllBytes($vdfPath)
                for ($i = 0; $i -le ($vdfBytes.Length - $targetBytes.Length); $i++) {
                    $m = $true
                    for ($j = 0; $j -lt $targetBytes.Length; $j++) {
                        if ($vdfBytes[$i + $j] -ne $targetBytes[$j]) { $m = $false; break }
                    }
                    if ($m) { $vdfSynced = $true; break }
                }
            }
        }

        if (-not $vdfSynced -and -not $alreadyRunning -and -not $DryRun) {
            Write-Host "[2.5/4] 检测到 Steam 快捷方式尚未绑定「$appDisplay」，正在自动同步..." -ForegroundColor Yellow
            & (Join-Path $PSScriptRoot 'bind_steam.ps1') -RuntimeDir $rt -GameDir $GameDir -SteamDir $steamDir -AccountId $acctId
            $st = Read-EmperorState -RuntimeDir $rt
            if ($st -and $st.steamRunGameId) { $runGameId = [string]$st.steamRunGameId }
        }

        if ($runGameId) {
            $steamUri = "steam://rungameid/$runGameId"
            if ($DryRun) {
                Write-Host "[DryRun] 将通过 Steam 启动「$appDisplay」: $steamUri" -ForegroundColor Cyan
                exit 0
            }
            if (@(Get-Process -Name 'EADesktop' -ErrorAction SilentlyContinue).Count -eq 0 -and (Test-Path -LiteralPath $eaDesktopExe)) {
                Write-Host '正在通过桌面进程独立最小化启动 EA App（避免 Steam 误追踪卡「正在运行」）...' -ForegroundColor Yellow
                if (Start-EaDesktopDetached -ExePath $eaDesktopExe) {
                    Start-Sleep -Seconds 3
                }
            }
            Write-Host "[3/4] 正在通过 Steam 启动「$appDisplay」（自动显示游戏状态）..." -ForegroundColor Cyan
            Start-Process -FilePath $steamUri
            Start-Sleep -Milliseconds 1500
            exit 0
        }
    } else {
        Write-Host '[提示] 未检测到 Steam 运行，将直接启动离线端。' -ForegroundColor Yellow
    }
}

# EA service & EA Desktop
$eaService = Get-Service -Name 'EABackgroundService' -ErrorAction SilentlyContinue
if ($null -eq $eaService -or $eaService.Status -ne 'Running') {
    Write-Host '提示：EABackgroundService 未在运行，许可证验证可能需要 EA App 后台服务。' -ForegroundColor Yellow
} else {
    Write-Host '[3/4] EABackgroundService 运行正常。' -ForegroundColor Green
}

$eaProc = @(Get-Process -Name 'EADesktop' -ErrorAction SilentlyContinue)
if ($eaProc.Count -eq 0 -and (Test-Path -LiteralPath $eaDesktopExe)) {
    if ($DryRun) {
        Write-Host "[DryRun] 检测到 EADesktop 未运行，将最小化启动: $eaDesktopExe" -ForegroundColor Yellow
    } else {
        Write-Host '正在通过桌面进程独立最小化启动 EA App 以维持许可证会话...' -ForegroundColor Yellow
        if (Start-EaDesktopDetached -ExePath $eaDesktopExe -InsideSteam:$SteamWait) {
            Start-Sleep -Seconds 3
        }
    }
}

$launchArgs = $null
if ($weaponProfile) {
    $launchArgs = "-dataPath `"./ModData/$weaponProfile`""
} elseif (-not $Original -and $st -and $st.frostyModProfile) {
    $modFolder = Join-Path $GameDir ("ModData\" + [string]$st.frostyModProfile)
    if (Test-Path -LiteralPath $modFolder) {
        $launchArgs = "-dataPath `"ModData/$($st.frostyModProfile)`""
        Write-Host "[4/4] 检测到 Frosty ModData，将附加参数: $launchArgs" -ForegroundColor Cyan
    }
}

if ($DryRun) {
    Write-Host "[DryRun] 将执行: $gameExe $launchArgs (WorkingDirectory=$GameDir)" -ForegroundColor Cyan
    if (-not $Original) {
        Write-Host "[DryRun] 并将后台无感挂载 30 钩强化 AI: $aiInjector" -ForegroundColor Cyan
    }
    exit 0
}

if (-not $alreadyRunning) {
    Write-Host '[4/4] 正在启动 BF1OFFLINE.exe...' -ForegroundColor Cyan
    if ($launchArgs) {
        Start-Process -FilePath $gameExe -ArgumentList $launchArgs -WorkingDirectory $GameDir
    } else {
        Start-Process -FilePath $gameExe -WorkingDirectory $GameDir
    }
    if (-not $Original -and (Test-Path -LiteralPath $aiInjector)) {
        $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Start-Process -FilePath $psExe -ArgumentList "-WindowStyle Hidden -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$aiInjector`" -RuntimeDir `"$rt`"" -WorkingDirectory $rt -WindowStyle Hidden
        Write-Host '[4/4] 已启动后台 AI 双引擎自动挂载器。' -ForegroundColor Green
    }
}

if ($SteamWait) {
    $seen = $alreadyRunning
    if (-not $seen) {
        for ($i = 0; $i -lt 35; $i++) {
            if (@(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue).Count -gt 0) {
                $seen = $true
                break
            }
            Start-Sleep -Seconds 1
        }
    }
    if ($seen) {
        $missingChecks = 0
        while ($missingChecks -lt 2) {
            Start-Sleep -Seconds 3
            if (@(Get-Process -Name 'BF1OFFLINE' -ErrorAction SilentlyContinue).Count -gt 0) {
                $missingChecks = 0
            } else {
                $missingChecks++
            }
        }
    }
    exit 0
}

Write-Host '已提交启动请求，祝游戏愉快！' -ForegroundColor Green
Start-Sleep -Milliseconds 1200
exit 0
