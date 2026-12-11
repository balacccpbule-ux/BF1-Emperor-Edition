# AGENTS.md — Automated Runbook for AI Coding / Ops Agents (v2.0.5)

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

1. **Zero Python Dependency**: All orchestration (`setup.ps1`, `launch.ps1`, `bind_steam.ps1`, `inject_enhanced_ai.ps1`, `apply_configs.ps1`, `set_difficulty.ps1`, `emperor_ai_ctl.ps1`, `toggle_onelife.ps1`) runs natively on Windows PowerShell 5.1 + .NET Framework. `BF1BotLauncher.exe --run-module ...` carries its own embedded Python runtime.
2. **33-Hook AI Stack + Optional 4-Hook OneLife**:
   - `inject_enhanced_ai.ps1` applies Layer 2 (`base_patches`, `targeting_p2_patches`, `nav_patches`, `medic_safe_revive` + memory tuning, `nav_door_fix`, `nav_corridor_v2`), 5 micro-patches, 14-hook `bf1_ai_brain` (+ `smoke_boost=0x0F`), 16-hook `bf1_vehicle_brain` (`flags=0x3CF` for immediate AI vehicle deployment), and 3-hook **`BF1-Emperor-AI v1.0.5`** (`balacccpbule-ux/BF1-Emperor-AI`: 254-bot clash, aggressive defender counter-assault, 2-tier physical+nav anti-stuck, vehicle-occupant isolation, anti-clump & anti-rear-idle, and All-Out Human ManDown Instant-Revive Rescue — verified Syringe medic priority within 110m, closer-medic handoff, direct close-range `SupportTask` commit via `0x0A8F90`+`0x0A8B00` at `<= 3.8m`, 30Hz instant syringe turbo & unfreeze, verified `/Smoke/` screen, 65m guard cordon/threat clear, dynamic `medic_safe_revive` bypass).
   - When `<RuntimeDir>\OneLifeBreakthrough\enabled.flag` is `1`, it also injects the 4-hook **`BF1-OneLife-Breakthrough`** module (`modules\OneLifeBreakthrough\`: 100-ticket Operations wave per sector, ManDown revive protection, instant Overtime & Retreat-Phase skip via Frostbite Live World `ServerCapturePointEntity` iterator + `setOwnerTeam` + retreating-defender clear + 120-cycle enforcement, and half-strength dual-side bot respawn).
3. **Windows Low Integrity Bypass**: If the repo is extracted inside a Low-Integrity directory (`S-1-16-4096`), `setup.ps1` isolates runtime executables (`BF1BotAI/`, `EmperorAI/`, `OneLifeBreakthrough/`, `inject_enhanced_ai.ps1`, `bf1_steam_launch.ps1`, `state.json`) under `%LOCALAPPDATA%\BF1Emperor` (`-RuntimeDir` override supported) so `BF1OFFLINE.exe` runs at Medium Integrity.
4. **Steam `steam_appid.txt` Hijack Prevention**: `bind_steam.ps1` sets `shortcuts.vdf` `StartDir` to `"<RuntimeDir>\"` (outside `$GameDir`) so Steam displays **`战地™1 (帝皇版)`** instead of hijacking back to `Battlefield™ 1`.
5. **Safe Binary `shortcuts.vdf` Merger**: `bind_steam.ps1` preserves ALL existing non-Steam shortcuts in `shortcuts.vdf`, upserting only the `战地™1 (帝皇版)` entry (`appid = (CRC32(UTF8(Exe + AppName)) | 0x80000000)`).
6. **Credential Safety**: `apply_configs.ps1` and `toggle_onelife.ps1` NEVER overwrite existing `EA_email`, `EA_password`, or `[Player] Name` in `<GameDir>\config.txt`.
7. **File Encoding Rules**:
   - All `.ps1` files containing non-ASCII text MUST remain **UTF-8 with BOM + CRLF**.
   - All `.bat` wrappers MUST remain **UTF-8 without BOM + CRLF** and `chcp 65001 >nul`.

## 3. Script Reference & CLI Switches

| Script | Purpose | Key Flags |
| --- | --- | --- |
| `scripts\setup.ps1` | End-to-end installer (33-hook AI + OneLife + ReShade + Steam) | `-GameDir`, `-RuntimeDir`, `-Difficulty <0..4>`, `-BotCount <int>`, `-Proxy <url>`, `-SkipReShade`, `-SkipSteam`, `-SkipProfSave`, `-SkipDownload`, `-NonInteractive`, `-DryRun`, `-AutoLaunch` |
| `scripts\launch.ps1` | Daily launcher | `-DryRun`, `-NoSteam`, `-SteamWait`, `-Original`, `-RuntimeDir` |
| `scripts\apply_configs.ps1` | Apply `user.cfg`, `PROFSAVE_profile`, `bf1bot_tweaks.ini`, `ReShade`, `[Bots]` | `-GameDir`, `-BotCount`, `-SkipReShade`, `-SkipProfSave`, `-DryRun` |
| `scripts\bind_steam.ps1` | Safe binary VDF upsert + grid art + Steam restart | `-RuntimeDir`, `-GameDir`, `-SteamDir`, `-TestVdfPath <path>`, `-NoRestart`, `-DryRun` |
| `scripts\inject_enhanced_ai.ps1` | Headless 33-hook AI (+ optional 4-hook OneLife) injector | `-RuntimeDir`, `-Difficulty <0..4>`, `-TimeoutSec`, `-DryRun` |
| `scripts\set_difficulty.ps1` | Set persistent + live AI difficulty | `-Level <0..4>`, `-RuntimeDir` |
| `scripts\emperor_ai_ctl.ps1` | Inspect/control `BF1-Emperor-AI` (`status`, `order`, `inject`, `rollback`) | `-Action <status\|order\|inject\|rollback>`, `-Order <auto\|follow\|charge>`, `-RuntimeDir`, `-DryRun` |
| `scripts\toggle_onelife.ps1` | Toggle 50v50 One-Life Breakthrough mode & inspect status | `-Enable`, `-Disable`, `-Status`, `-GameDir`, `-RuntimeDir` |

## 4. Verification Checklist for Agents

```powershell
# 1. Verify installer & launcher dry-runs
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\setup.ps1" -NonInteractive -DryRun
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\launch.ps1" -DryRun

# 2. Verify headless injector, EmperorAI & OneLife controls
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\inject_enhanced_ai.ps1" -DryRun
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\emperor_ai_ctl.ps1" -Action status -DryRun
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\scripts\toggle_onelife.ps1" -Status

# 3. After live launch (30-60s post-start), verify AI hooks & difficulty=4(hell)
Get-Content "%LOCALAPPDATA%\BF1Emperor\ai_inject.log" -Tail 30
```

### Exit Codes (`setup.ps1` / `launch.ps1`)
- `0`: Success (or `-DryRun` passed).
- `1`: Missing Battlefield 1 installation / core mod files (`BF1OFFLINE.exe`, `dinput8.dll`, `bf1bot.dll`) or bad parameters.
- `2`: Download/hash verification failure or Steam refused clean shutdown (`BF1OFFLINE.exe` still running).
- `3`: Live `config.txt` lacks valid EA credentials (only when launching manually if user hasn't filled `EA_email`/`EA_password` yet — note `setup.ps1` warns cleanly).
