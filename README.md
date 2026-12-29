# 战地™1 (帝皇版) — 一键整合包 / BF1 Emperor Edition (v2.0.8)

专为《战地 1》（Battlefield 1）离线人机对战打造的全自动安装与一键启动整合包，同时面向**真人玩家双击使用**与 **AI Agent（Codex / Claude Code / Antigravity 等）非交互式一键部署**。

> **免责与隐私边界**：本仓库及 Release 整合包**不包含** EA 游戏本体文件、官方二进制 DLL、任何个人 `config.txt` 账号密码、本地存档或 Steam 登录信息。首次安装时会自动从上游官方 Release 拉取并校验 `BF1Bot-AI-Enhanced` 与 `BF1-Emperor-AI`。

---

## v2.0.8 离线武器与医疗救援

普通离线对局和一命突破共用原桌面快捷方式与 `ModData\Emperor`。配装保留原选择。M1907 扫荡保留 770 射速和 41 发，恢复原厂后坐、散布。新加入费德洛夫、12G、马提尼、四职业强化武器和精英主武器。原有 MG14/17、SMG 08/18 和费罗梅尔停止手枪继续保留。

启动时校验本机数据并合并 27 项 AI 禁用规则。游戏运行时保持原有资源。下次从原入口启动前自动应用本地待更新包，并保留旧资源。没有本地包的安装沿用原来的 Frosty 方案。第三方模组、本机生成的数据和本次医疗 AI 修订未随上游发行包发布。上游版本仍由 `manifest.json` 指定。

## 核心特性（v2.0.8）

1. **33 钩双引擎 + 帝皇战术 AI（默认最高难度 `4 = hell`）**
   - 自动挂载 **`icarusky1/BF1Bot-AI-Enhanced v1.0.0`** 的 14 钩步兵大脑 (`bf1_ai_brain.dll`) + 16 钩载具大脑 (`bf1_vehicle_brain.dll`) + 全套 Layer 2（含 `nav_corridor_v2` 走廊导航与 `medic_safe_revive` 参数调优）+ 烟雾掩体增强 (`smoke_boost=0x0F`)，无需第三方 GUI 启动器，也**无需本机安装 Python**。
   - 深度集成独立开源的 3 钩原生 C++ 战术大脑 **[`BF1-Emperor-AI v1.0.5`](https://github.com/balacccpbule-ux/BF1-Emperor-AI)**：
     - **254 人全覆盖 & 载具乘员隔离**：突破原版 79 人上限，并自动隔离载具驾驶员/炮手，配合 `vehicleFlags=0x3CF` 与 `bf1bot_tweaks.ini` 快速接管/重试调优，确保 AI 积极驾驶坦克、装甲车与飞机；
     - **防扎堆 & 防后点发呆**：主动接管 `goal_idx==-1`/旧战区失效目标/已占旗点与安全后点 AI，3.5s 后点发呆冲刺唤醒，所有旗点与对冲采用黄金角分散槽，4.5m 内聚集 `>=4` 名友军实时侧前驱散；
     - **鼓励双方前线对冲 & 高攻击欲望防守反攻**：双方 45m 内见敌主动压进对枪，防守方遇袭/掉点直接锁敌强攻清点，安全期约 55% 先锋主动迎击靠近旗点 65m 内的进攻部队（全部采用真实存活敌军坐标，零崖边排队 Bug），交火绝不背身撤退；
     - **二阶「物理脱困 + 寻路升级」防卡死**：采集真实移动意图（绝不打断架枪/狙击/救人），检测 2.5s 微观卡死与 6.5s 宏观绕圈，触发翻越跳跃 + 后撤侧滑，并逐级升级寻路（局部绕行 -> 跟随附近正常友军 -> 切点）；
     - **玩家倒地救援与战术热键**。F11 自动，F9 跟随，F10 突击。本地救援修订会优先寻找带针友军，核对倒地名单、垂直距离和接近进度。保留换针和蓄力时间，优先让一名后备医疗兵靠近，卡住时重试。
2. **可选 4 钩「40v40 一命突破」硬核模式 (`BF1-OneLife-Breakthrough`)**
   - 默认关闭（普通模式默认 **40v40 共 80 人满编**，`Count=79`、`match_player_limit=80`）；一键开启即切换至 `Breakthrough0` 40v40 一命突破（每阶段 80 进攻兵力，绝不改动账号密码）：
     - **倒地保护**：玩家倒地 (`ManDown`) 等待医疗兵救治期间绝不处决队友、绝不提前判败；
     - **回部署界面强制瞬时判败（含撤退期锁定旗点清理）**：玩家跳过救援或流血回到部署界面后，先清场再通过 Frostbite Live World 实体遍历器 + `RVA_GOAL_ARRAY` 双源扫描调用原生 `ServerCapturePointEntity::setOwnerTeam` 清理含**撤退期锁定蓝点**在内的全部旗点，并配合撤退防守方清场与 120 轮持久结算兜底，**强制跳过行动模式“点位不干净”与撤退期卡死**，立刻触发失败结算；
     - **半数减员解锁双方 Bot 增援**：当前战区存活总人数跌破开局人数一半（`alive < opening / 2`）后，自动解锁双方 Bot 复活增援（玩家仍保持一命制）；攻下当前战区推进下一阶段后，自动重置 40v40 兵力、补满 80 进攻兵力并重新锁定为一命制。
3. **多核与社区平衡画质调校**
   - 自动识别本机 CPU 核心/性能核数量生成 `user.cfg`，锁定 Frostbite 渲染线程与 `RenderAheadLimit 2`。
   - 仅覆写 `PROFSAVE_profile` 中的 25 项 DX11 画质与后处理开关（保留原有分辨率、FOV、灵敏度与键位，并自动备份 `.bak`）。
   - 部署社区调优版 `bf1bot_tweaks.ini`（进程优先级提升、禁用 EcoQoS 降频、高 L3/P-Core 亲和性、载具脱困与前线走廊修复）。
4. **ReShade 6.8.0 + REST + NiceGuy Shaders 光影预设**
   - 预置 `ReShade.ini`（自动跳过首次教程横幅 + 反转深度）与 `ReShadePreset.ini`（`NGLighting` 全局光照/AO + `FastSharp` 轻量锐化），自动赋权彻底消除红字无法保存提示。
5. **Windows 低完整性沙盒绕过 & Steam「战地™1 (帝皇版)」状态绑定**
   - 自动将运行时目录隔离在正常完整性路径 `%LOCALAPPDATA%\BF1Emperor`（绕过下载目录常见的 Low Integrity 权限拦截）。
   - 安全二进制 `shortcuts.vdf` 合并器保留全部已有非 Steam 快捷方式，仅新增/更新 **`战地™1 (帝皇版)`** 及其 `1238840` 官方封面网格图。

---

## 真人玩家 3 步快速开始

1. **下载整合包**
   - 前往 [Releases](https://github.com/balacccpbule-ux/BF1-Emperor-Edition/releases) 选择已发布的整合包并解压。v2.0.8 为本地迭代，旧版压缩包不包含本次武器整合。
   - *(也可直接 `git clone` 本仓库，`setup.ps1` 会自动联网拉取并 SHA-256 校验 `BF1Bot-AI-Enhanced` 与 `BF1-Emperor-AI`。)*
2. **双击 [`一键安装并启动.bat`](一键安装并启动.bat)**
   - 自动检测本机 Steam / EA 版战地 1 目录与 Steam 客户端；
   - 自动拉取并校验 `BF1BotAI`（已有 `BF1OFFLINE.exe` 仅下 25 MB 轻量版，全新目录自动拉取 909 MB 完整底座）；
   - 自动写入优化配置、部署 ReShade 与全部 AI/一命模块、绑定 Steam 状态并生成 `战地1 帝皇版.lnk`。
   - 若游戏目录尚无 EA 账号凭据，会生成 `config.txt` 并提示填写离线测试账号后再次双击启动。
3. **日常游玩与快捷控制**
   - **[`一键启动战地1帝皇版.bat`](一键启动战地1帝皇版.bat)** / `战地1 帝皇版.lnk`：Steam 显示 **`正在玩 战地™1 (帝皇版)`**，后台自动完成 33 钩最高难度 AI 挂载。
   - **[`切换AI难度.bat`](切换AI难度.bat)**：热切换 `0=超新手 / 1=新手 / 2=无限制 / 3=困难 / 4=地狱`。
   - **[`查看帝皇AI实时战况.bat`](查看帝皇AI实时战况.bat)** / **[`切换帝皇AI战术指令.bat`](切换帝皇AI战术指令.bat)**：查看 3 钩战术大脑实时计数器或切换 `AUTO / FOLLOW / CHARGE`。
   - **[`开启40v40一命突破模式.bat`](开启40v40一命突破模式.bat)** / **[`关闭一命突破模式(恢复普通).bat`](关闭一命突破模式(恢复普通).bat)** / **[`查看一命突破战局状态.bat`](查看一命突破战局状态.bat)**：一键开关 40v40 一命突破模式或查看实时战局统计。

---

## AI Agent 接管说明

如果你是 AI Agent，请优先阅读 [`AGENTS.md`](AGENTS.md) —— 里面提供了全套非交互式命令行参数、状态文件结构、退出码约定与自动化验收命令。

---

## 常见问题

- **启动时提示“游戏配置文件不可用”**：关闭游戏后双击 **[`修复Steam状态显示.bat`](修复Steam状态显示.bat)** 即可自动刷新并对齐 `shortcuts.vdf`。
- **需要切回正版线上联机时**，请使用干净的官方游戏安装。复用同一目录时请先备份并移除游戏根目录内的离线组件，包括 `dinput8.dll`、`bf1bot.dll`、`2042LSX.dll`、`dxgi.dll`、Frosty 附带的 `CryptBase.dll` 与 `ReshadeEffectShaderToggler.addon64`，还原离线覆盖前的 `dbdata.dll.online_bak` 并验证官方游戏文件。不要改动 Windows 系统目录。
- **网络下载 GitHub 慢或需代理**：运行 `scripts\setup.ps1 -Proxy http://127.0.0.1:7890`（或由脚本自动读取系统代理/常用本地代理端口）。

---

## 致谢

- [`Misaka_Mikoto_01`](https://space.bilibili.com/519603070) — BF1BOT 离线对战底层框架原作者
- [`icarusky1/BF1Bot-AI-Enhanced`](https://github.com/icarusky1/BF1Bot-AI-Enhanced) — 30 钩独立步兵大脑 `bf1_ai_brain` & 载具大脑 `bf1_vehicle_brain` 作者
- [`balacccpbule-ux/BF1-Emperor-AI`](https://github.com/balacccpbule-ux/BF1-Emperor-AI) — 3 钩 254 人帝皇战术 AI 独立增强模组
- ReShade 6.8.0 / REST (`ReshadeEffectShaderToggler`) / NiceGuy Shaders 开源社区
