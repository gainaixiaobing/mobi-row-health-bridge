# mobi-row-health-bridge · 小莫划船机 → Apple 健康

把小莫智能水阻划船机（莫比健身 / mobi sport）的每一次划船，接进 iPhone 的「健康」App。

官方 App 已经停服、双端下架，机身又没有可操作面板——不自己接一条链路，这台机器连「看见数据」都做不到。本项目在 Apple 平台上重建这条本地通路：**手机 / 电脑直连器械蓝牙，解析，落本机，写健康，全程不经过任何服务器。**

> 非官方项目，与莫比、小莫、小米均无关联；仅用于读取使用者本人自有设备的数据。

> **项目状态：已冻结（2026-12-14）**。Gate 4 手表真机验收受阻于 Xcode 27.2 无法注册 watchOS 26.6.1；Series 8 又不能升级 watchOS 27。恢复条件：并装 Xcode 26.x 完成手表注册、打开「开发者模式」，或等 Xcode 27.x 修复该问题。
>
> 2026-12-26 只做了脱敏、核心包修正与 CI/工程收敛，**未做真机验收**；Gate 2 / Gate 3 / Gate 4 仍未完成，项目仍处于冻结状态，不要当作已可用。

---

## 状态（2026-12-14）

| 部分 | 状态 |
|---|---|
| Gate 0 协议侦察 | ✅ 实机完成：V2 / MRH 平台，**标准 FTMS** |
| Gate 1 帧解码 | ✅ `2AD1` 25 字节布局自洽，131 帧实机验证 |
| macOS 探头 `scripts/probe.swift` | ✅ 扫描 / 连接 / 读身份 / 录 `2AD1` |
| Gate 2 iOS 只读 MVP | 🟡 已安装到 iPhone 并启动；待 30 分钟实机验收 |
| Gate 3 写入「健康」 | 🟡 已安装到 iPhone；待真机授权验证 |
| Gate 4 watchOS 联动 | 🟡 M1 软件骨架完成、编译通过；真机配对卡在 Developer Mode（watchOS 26.6.1），未装表；2026-12-14 深夜复测确认 Xcode 27.2 无法注册 watchOS 26.6.1，Series 8 不能升 watchOS 27（见 [docs/gate4.md](docs/gate4.md) §9） |

## 这台设备（实测；标识已脱敏）

- 小莫智能水阻划船机，广播名 `MB-MRH-<DEVICE_SUFFIX>`，型号 `"MRH"`（ID `9`），序列号 `<DEVICE_SERIAL>`
- 水阻、无极调阻：**没有电子阻力**（`8806 = 0`）
- 没有面板；隐藏式 BLE，静止后静默，**拉一下把手才唤醒**
- **标准 FTMS**：`1826 / 2AD1`，约 1 Hz，25 字节；私有 `8800` 只用于身份与配置，实测不推运动数据

## 能拿到什么

| 字段 | 编码 | 备注 |
|---|---|---|
| 桨频 | `u8 / 2` | spm |
| 桨数 | `u16` | 累计 |
| 距离 | `u24` | 米 |
| 配速 | `u16` | `speed = 500 / pace`；0 = 静止 |
| 功率 | `s16` | W，设备估算，非标定 |
| 热量 | `u16` | kcal，设备估算 |
| 时长 | `u16` | 设备侧有效运动时间，不含连接空闲 |

心率不在其中：机器没有传感器，`2ACC` 也没声明；需要的话外接 `180D` 胸带。

## 工作原理

```
小莫划船机 ──BLE GATT（1826 服务 / 2AD1 通知，约 1 Hz）──▶ iPhone / Mac
                                                            │
                                                            ├─ 本地库：会话 + 1 Hz 采样
                                                            └─ HealthKit：划船训练 + 心率
```

## 路线图

| 门 | 状态 | 内容 |
|---|---|---|
| Gate 0 | ✅ | 服务表、身份、能力位 |
| Gate 1 | ✅ | `2AD1` 布局、样本帧、自洽校验 |
| Gate 2 | 🟡 | iOS 只读 MVP：连接、实时、历史、CSV（已安装；待 30 分钟实机验收） |
| Gate 3 | 🟡 | 写入「健康」：`HKWorkout(.rowing)` + 能量 / 距离（iOS 18+）；已安装，待真机授权 |
| Gate 4 | 🟡 | watchOS 联动：M1 软件骨架（共享 BLE 客户端 + watchOS 三屏 + HKWorkoutSession）；未装表；2026-12-14 晚真机配对卡在 Developer Mode |

**不做**：调阻（硬件没有）、跑步机电机控制、云端同步、账号体系、GymKit（硬件不支持）。

## 快速开始

```bash
# 先拉 3–5 下把手，让器械从静默状态醒来
swift scripts/probe.swift list                     # 列出附近 BLE 设备
swift scripts/probe.swift connect name:MB-MRH      # 连接、读身份、订阅 2AD1
```

探头只读：读取身份特征、订阅通知，**不向任何特征写入数据**。解码规则见 [docs/protocol-notes.md](docs/protocol-notes.md)。

### iPhone App

> 交付目标：**iOS 17+ / iPhone-only**。工程未启用 Mac Catalyst（`SUPPORTS_MACCATALYST = NO`）。
>
> 工程文件由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成，`.xcodeproj` 不入库；核心包配置只由 `MobiRowerCore/Package.swift` 定义，App 通过本地 Swift Package 引用。签名 Team 在 `project.yml` 中是占位符 `<PERSONAL_TEAM_ID>`，请改成自己的 Team。

```bash
xcodegen generate        # 生成 MobiRowHealthBridge.xcodeproj（本地产物，已 gitignore）
open MobiRowHealthBridge.xcodeproj
```

用 Xcode 选已连接的 iPhone 13 → Run（2026-12-14 已登录 Apple ID 并完成带签名构建/安装；本仓库不保存个人 Team ID）。
先拉 3–5 下把手唤醒 → 点「扫描划船机」→ 点 `MB-MRH-<DEVICE_SUFFIX>` → 开始划。
实时仪表盘、历史详情、CSV 导出与 30 分钟验收步骤见 [docs/gate2.md](docs/gate2.md)。

核心包单测（GitHub Actions 运行同一命令）：

```bash
swift test --package-path MobiRowerCore
```

## 文档

- [docs/protocol-notes.md](docs/protocol-notes.md) —— GATT 表、`2AD1` 字段偏移、实测样本帧
- [docs/gate0-report.md](docs/gate0-report.md) —— 这次实测做了什么、结论与交接清单
- [docs/gate2.md](docs/gate2.md) —— Gate 2 iOS 只读 MVP：规则、数据结构、验证与验收步骤
- [docs/gate3.md](docs/gate3.md) —— Gate 3 写「健康」：写入规则、去重、权限与真机验收
- [docs/gate4.md](docs/gate4.md) —— Gate 4 watchOS M1：共享 BLE 层、三屏、HKWorkoutSession、手机写健康默认关闭；含 2026-12-14 晚手表真机连接阻塞记录
- [docs/vision.md](docs/vision.md) —— 产品愿景与 v1 范围：watchOS 联动、数据归属、验收标准
- [docs/device.md](docs/device.md) —— 设备事实与已知行为

## 来源与致谢

- **OpenMOBI**（[q1ngyang/open-mobifitness](https://github.com/q1ngyang/open-mobifitness)，Apache-2.0）——莫比四族蓝牙协议、机型能力表、`2AD1` 字段布局的逆向成果。本项目的协议知识来自它；Apple 平台实现是独立重写，不包含原厂 APK 或反编译产物。
- **mijia-bp-health-bridge**（[gainaixiaobing/mijia-bp-health-bridge](https://github.com/gainaixiaobing/mijia-bp-health-bridge)）——「设备直连、本机处理、写系统健康」的架构参照。
- nRF Connect —— 现场侦察工具。

完整归属见 [NOTICE](NOTICE)。

## 隐私

- 仓库内的设备广播名后缀、序列号、Personal Team ID、iPhone UDID 与局域网 IP 均已替换为占位符（如 `<DEVICE_SERIAL>`、`<PERSONAL_TEAM_ID>`、`<IPHONE_UDID>`、`<LAN_IP>`）；真实本机信息只写在 `device.local.md`（已 gitignore）。
- `.gitignore` 覆盖本机密文/日志/证书/签名文件（`*.pem`、`*.log`、`*.p12`、`*.mobileprovision`、`.env*`、`*.local.*` 等）。
- 数据只进本机与健康 App，不上传，不含统计 SDK。
- 脱敏只阻止继续扩散；历史提交是否重写由仓库所有者另行决定（未 force push）。

## License

Apache-2.0，见 [LICENSE](LICENSE)。衍生自 OpenMOBI 的协议研究，保留其归属声明。