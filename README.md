# 战地™1 (帝皇版) — 一键整合包 / BF1 Emperor Edition

专为《战地 1》（Battlefield 1）离线人机对战打造的全自动安装与一键启动整合包，同时面向**真人玩家双击使用**与 **AI Agent（Codex / Claude Code / Antigravity 等）非交互式一键部署**。

> **免责与隐私边界**：本仓库及 Release 整合包**不包含** EA 游戏本体文件、官方二进制 DLL、任何个人 `config.txt` 账号密码、本地存档或 Steam 登录信息。首次安装时会自动从上游官方 Release 拉取并校验 `BF1Bot-AI-Enhanced`。

---

## 核心特性

1. **双引擎 30 钩强化 AI（默认最高难度 `4 = hell`）**
   - 自动挂载 **`icarusky1/BF1Bot-AI-Enhanced v1.0.0`** 的 14 钩步兵大脑 (`bf1_ai_brain.dll`) + 16 钩载具大脑 (`bf1_vehicle_brain.dll`) + Layer 2 / 微补丁，无需打开第三方 GUI 启动器，也**无需本机安装 Python**。
   - 默认人机数量：`Count=63`（64 人满编征服 / 行动大厅），支持热切换 0~4 档难度。
2. **多核与社区平衡画质调校**
   - 自动识别本机 CPU 核心/性能核数量生成 `user.cfg`，锁定 Frostbite 渲染线程与 `RenderAheadLimit 2`。
   - 仅覆写 `PROFSAVE_profile` 中的 25 项 DX11 画质与后处理开关（保留玩家原有的分辨率、FOV、灵敏度与键位，并自动备份 `.bak`）。
   - 部署社区调优版 `bf1bot_tweaks.ini`（进程优先级提升、禁用 EcoQoS 降频、高 L3/P-Core 亲和性、`soldier/vehicle` 脱困优化）。
3. **ReShade 6.8.0 + REST + NiceGuy Shaders 光影预设**
   - 预置 `ReShade.ini`（自动跳过首次教程横幅 + 反转深度）与 `ReShadePreset.ini`（`NGLighting` 全局光照/AO + `FastSharp` 轻量锐化）。
   - 自动赋予配置文件 `BUILTIN\Users:(M)` 写入权限，彻底消除红字无法保存提示。
4. **Windows 低完整性沙盒绕过 & Steam「战地™1 (帝皇版)」状态绑定**
   - 自动将运行时目录放在正常完整性路径 `%LOCALAPPDATA%\BF1Emperor`（绕过聊天软件/浏览器下载目录常见的 Low Integrity 权限拦截）。
   - 使用安全二进制 VDF 合并器，**保留你原有的全部非 Steam 游戏快捷方式**，仅新增或更新 **`战地™1 (帝皇版)`** 及其 `1238840` 官方封面网格图。

---

## 真人玩家 3 步快速开始

1. **下载整合包**
   - 前往 [Releases](https://github.com/balacccpbule-ux/BF1-Emperor-Edition/releases) 下载最新 `BF1-Emperor-Edition-v1.0.0.zip`（含内置 ReShade 与着色器），解压到任意英文或中文路径。
   - *(也可直接 `git clone` 本仓库，`setup.ps1` 支持联网补全资源。)*
2. **双击 [`一键安装并启动.bat`](一键安装并启动.bat)**
   - 自动检测本机 Steam / EA 版战地 1 目录与 Steam 客户端；
   - 自动从 `icarusky1/BF1Bot-AI-Enhanced` 官方 Release 拉取并 SHA-256 校验 `BF1BotAI`（若游戏目录已有 `BF1OFFLINE.exe` 则只下 25 MB 轻量版，全新目录则自动拉取 909 MB 完整离线底座）；
   - 自动写入全部优化配置、安装 ReShade 预设、绑定 Steam 状态并生成桌面/目录快捷方式 `战地1 帝皇版.lnk`。
   - 若游戏目录尚无 EA 账号凭据，安装脚本会生成 `config.txt` 并提示你填入离线测试账号后再次双击启动。
3. **日常游玩**
   - 双击 **`战地1 帝皇版.lnk`** 或 **`一键启动战地1帝皇版.bat`**，Steam 好友列表将自动显示 **`正在玩 战地™1 (帝皇版)`**，后台静默等待游戏就绪并完成 30 钩最高难度 AI 挂载。
   - 想对局中或启动前调整难度：双击 **`切换AI难度.bat`**（`0=超新手 / 1=新手 / 2=无限制 / 3=困难 / 4=地狱`）。

---

## AI Agent 接管说明

如果你是 AI Agent，请优先阅读 [`AGENTS.md`](AGENTS.md) —— 里面提供了全套非交互式命令行参数、状态文件结构、退出码约定与自动化验收命令。

---

## 常见问题

- **启动时提示“游戏配置文件不可用”**：通常是因为 Steam 尚未重新加载 `shortcuts.vdf` 却直接呼起了旧 `AppID`。关闭游戏后双击 **`修复Steam状态显示.bat`** 即可自动刷新并对齐。
- **需要切回正版线上联机**：切回在线前请备份并移除游戏目录内的 `dinput8.dll`、`bf1bot.dll`、`2042LSX.dll`、`dxgi.dll` 与 `ReshadeEffectShaderToggler.addon64`，并还原离线覆盖前的 `dbdata.dll.online_bak`。
- **网络下载 GitHub 慢或需代理**：运行 `scripts\setup.ps1 -Proxy http://127.0.0.1:7890`（或由脚本自动读取系统代理/常用本地代理端口）。

---

## 致谢

- [`Misaka_Mikoto_01`](https://space.bilibili.com/519603070) — BF1BOT 离线对战底层框架原作者
- [`icarusky1/BF1Bot-AI-Enhanced`](https://github.com/icarusky1/BF1Bot-AI-Enhanced) — 独立步兵大脑 `bf1_ai_brain` & 载具大脑 `bf1_vehicle_brain` 作者
- ReShade 6.8.0 / REST (`ReshadeEffectShaderToggler`) / NiceGuy Shaders 开源社区
