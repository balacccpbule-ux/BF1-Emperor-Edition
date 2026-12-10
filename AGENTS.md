# AGENTS.md — Automated Runbook for AI Coding / Ops Agents

This repository provides a **zero-Python**, deterministic, non-interactive installation and one-click launch toolchain for **Battlefield 1 Offline Emperor Edition (`战地™1 (帝皇版)`)** on Windows x64 (`Windows PowerShell 5.1+`).

## 1. Quick One-Command Install & Launch (Agent Mode)

```powershell
# Inspect detected paths and planned actions without modifying anything
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\setup.ps1" -NonInteractive -DryRun

# Full non-interactive setup + one-click launch (auto-detects BF1, Steam, CPU cores, proxy)
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\setup.ps1" -NonInteractive -AutoLaunch
```

If Steam / BF1 is in a non-standard path or behind a local HTTP proxy:

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\setup.ps1" `
  -GameDir "Q:\SteamLibrary\steamapps\common\Battlefield 1" `
  -Proxy "http://127.0.0.1:7890" `
  -Difficulty 4 `
  -BotCount 63 `
  -NonInteractive `
  -AutoLaunch
```

## 2. Architecture & Design Constraints (Read Before Editing)

1. **Zero Python Dependency**: All orchestration (`setup.ps1`, `launch.ps1`, `bind_steam.ps1`, `inject_enhanced_ai.ps1`, `apply_configs.ps1`, `set_difficulty.ps1`) runs natively on Windows PowerShell 5.1 + .NET Framework. `BF1BotLauncher.exe --run-module ...` carries its own embedded Python runtime.
2. **Windows Low Integrity Bypass**: If the repo is extracted inside a Low-Integrity directory (e.g. a chat client download folder carrying `S-1-16-4096`), `setup.ps1` isolates the runtime executables (`BF1BotAI/`, `inject_enhanced_ai.ps1`, `bf1_steam_launch.ps1`, `state.json`) under `%LOCALAPPDATA%\BF1Emperor` (`-RuntimeDir` override supported) so `BF1OFFLINE.exe` runs at Medium Integrity and can write `ReShade.ini` and `BF1Offline.db`.
3. **Steam `steam_appid.txt` Hijack Prevention**: BF1 directories often contain `steam_appid.txt` (`1238840`). `bind_steam.ps1` sets `shortcuts.vdf` `StartDir` to `"<RuntimeDir>\"` (outside `$GameDir`) so Steam displays **`战地™1 (帝皇版)`** instead of hijacking back to `Battlefield™ 1`.
4. **Safe Binary `shortcuts.vdf` Merger**: `bind_steam.ps1` parses and preserves ALL existing non-Steam shortcuts in `shortcuts.vdf`, upserting only the `战地™1 (帝皇版)` entry (`appid = (CRC32(UTF8(Exe + AppName)) | 0x80000000)`).
5. **Credential Safety**: `apply_configs.ps1` NEVER overwrites existing `EA_email`, `EA_password`, `[Player] Name`, or `[Match] Mode` in `<GameDir>\config.txt`. It only ensures `[Bots]` tuning keys (`Count`, `BayonetCharge`, `AimErrorPercent`, `ArmorResponse`, `DefenderCounterattack`, `Squad`) are applied.
6. **File Encoding Rules**:
   - All `.ps1` files containing non-ASCII text MUST remain **UTF-8 with BOM**.
   - All `.bat` wrappers MUST remain **UTF-8 without BOM** with **CRLF** and `chcp 65001 >nul`.

## 3. Script Reference & CLI Switches

| Script | Purpose | Key Flags |
| --- | --- | --- |
| `scripts\setup.ps1` | End-to-end installer | `-GameDir`, `-RuntimeDir`, `-Difficulty <0..4>`, `-BotCount <int>`, `-Proxy <url>`, `-SkipReShade`, `-SkipSteam`, `-SkipProfSave`, `-SkipDownload`, `-NonInteractive`, `-DryRun`, `-AutoLaunch` |
| `scripts\launch.ps1` | Daily launcher | `-DryRun`, `-NoSteam`, `-SteamWait`, `-Original`, `-RuntimeDir` |
| `scripts\apply_configs.ps1` | Apply `user.cfg`, `PROFSAVE_profile`, `bf1bot_tweaks.ini`, `ReShade`, `[Bots]` | `-GameDir`, `-BotCount`, `-SkipReShade`, `-SkipProfSave`, `-DryRun` |
| `scripts\bind_steam.ps1` | Safe binary VDF upsert + grid art + Steam restart | `-RuntimeDir`, `-GameDir`, `-SteamDir`, `-TestVdfPath <path>`, `-NoRestart`, `-DryRun` |
| `scripts\inject_enhanced_ai.ps1` | Headless 30-hook AI injector | `-RuntimeDir`, `-Difficulty <0..4>`, `-TimeoutSec`, `-DryRun` |
| `scripts\set_difficulty.ps1` | Set persistent + live AI difficulty | `-Level <0..4>`, `-RuntimeDir` |

## 4. Verification Checklist for Agents

```powershell
# 1. Verify runtime state & dry-run launch
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\launch.ps1" -DryRun

# 2. Verify headless injector dry-run
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\BF1Emperor\inject_enhanced_ai.ps1" -DryRun

# 3. After live launch (30-60s post-start), verify AI hooks & difficulty=4(hell)
Get-Content "%LOCALAPPDATA%\BF1Emperor\ai_inject.log" -Tail 25
```

### Exit Codes (`setup.ps1` / `launch.ps1`)
- `0`: Success (or `-DryRun` passed).
- `1`: Missing Battlefield 1 installation / core mod files (`BF1OFFLINE.exe`, `dinput8.dll`, `bf1bot.dll`) or bad parameters.
- `2`: Download/hash verification failure or Steam refused clean shutdown (`BF1OFFLINE.exe` still running).
- `3`: Live `config.txt` lacks valid EA credentials (only when launching manually if user hasn't filled `EA_email`/`EA_password` yet — note `setup.ps1` warns cleanly).
