# 产品愿景与 v1 范围（watchOS 联动）

2026-12-14 · 状态：**已确认，按推荐方案进入实施**（用户同意继续）。本文件是给 dsh 的实施说明；与代码冲突时，先改这里，再改代码。

## 0. 一句话

让一台没有屏幕、没有服务器、没有 App 的划船机，重新变成 Apple 健康里一条完整的划船训练——**拉桨即开始，手表管心率，项目管专业数据，全程不出本机。**

## 1. 产品原则

1. **本地优先**：没有账号、没有云、没有统计 SDK；数据只在本机与健康 App。
2. **只读设备**：不写 `2AD9` / `880F` / `88FF`，不碰 DFU；硬件没有电子阻力。
3. **Workout 归手表**：有手表时，训练记录由 watchOS 的 `HKWorkoutSession` 产生；手机不再写第二条。
4. **健康只放标准数据**：时长、距离、活动能量、心率；桨频/功率/桨数留在项目自己的库里。
5. **不承诺拿不到的数据**：FTMS 只有 1 Hz，没有每桨拉力曲线，UI 不画。

## 2. 现状

| 能力 | 状态 | 证据 / 缺口 |
|---|---|---|
| 设备识别与 GATT 表 | ✅ 实机 | `MB-MRH-<DEVICE_SUFFIX>`、型号 ID 9、无电子阻力 |
| `2AD1` 解码 | ✅ 实机 | 131 帧全部消费 25 字节；四帧回归 fixture |
| macOS 探头 | ✅ 可用 | 扫描 / 连接 / 读身份 / 录帧 / 断线重连 |
| iOS 只读 MVP | 🟡 已装机 | 30 项测试、generic 构建通过；2026-12-14 已装到 iPhone 13；未跑 30 分钟 |
| 写「健康」（摘要） | 🟡 已装机 | 39 项测试、构建通过；已装 iPhone 13；未真机授权 |
| 签名 / 装机 | ✅ 已解除 | 2026-12-14 登录 Apple ID 后签名、安装、启动均成功（iPhone 13） |
| watchOS 联动 | 🟡 M1 软件骨架 | 共享 `RowerBLEClient`、watchOS 三屏、HKWorkoutSession；编译通过，未装表；2026-12-14 晚真机配对卡在 Developer Mode（watchOS 26.6.1），见 [docs/gate4.md](gate4.md) §8；深夜复测确认 Xcode 27.2 无法注册 watchOS 26.6.1、Series 8 不能升 watchOS 27，见 §9 |
| 手机写健康 | ✅ 默认关闭 | 设置里的开关，默认关；打开才用 Gate 3 的 `HealthKitWriter` |

## 3. v1 用户旅程（目标）

1. 戴上手表，点表盘复杂功能或 App 图标 → 进入「待命」。
2. 拉第一桨 → 手表自动开始训练（`HKWorkoutSession(.rowing, .indoor)`），心率开始采集。
3. 划行中：手表显示 **桨频 / 500 米配速 / 功率 / 心率 / 时间 / 距离**，可只保留 3 项大字。
4. 停桨 2.5 分钟 → 震动提示，点一下结束；或随时手动结束。
5. 结束 → 健康里出现**一条**划船训练（时长、距离、能量、心率）；手表显示摘要。
6. 手机 App 不再产生第二条 workout；历史与 CSV 仍可在手机查看（v1 先不同步手表采样）。

## 4. 功能清单

| 功能 | 说明 | 优先级 |
|---|---|---|
| 手表开始 / 结束 | `HKWorkoutSession` + `HKLiveWorkoutBuilder` | P0 |
| 手表直连器材 | watchOS CoreBluetooth 订阅 `2AD1` | P0 |
| 实时指标 | 桨频、配速、功率、心率、时间、距离 | P0 |
| 一条 workout | 结束时只保存一条，含手表与器材数据 | P0 |
| 手机端停止写 workout | 默认关闭，设置里可开 | P0 |
| 拉桨自动开始 | 首帧 `cadence>0 || power>0` 触发 | P1 |
| 停桨自动收尾 | 2.5 分钟全零 → 震动确认 | P1 |
| 震动节奏教练 | 目标桨频节拍 + 配速偏离提示 | P1 |
| 摘要页 | 平均/最快 500 米、峰值功率、桨频一致性 | P1 |
| 手机同步手表采样 | WatchConnectivity，用于 CSV/历史 | P1 |
| 表盘复杂功能 | 一键进入「待命」 | P2 |
| `session.json` 导出 | 给 muse 的稳定 schema | P2 |
| 局域网实时接口 | muse 实时读取（后话） | P3 |

## 5. 数据归属

| 数据 | 归属 | 说明 |
|---|---|---|
| 时长、距离、活动能量、心率 | 健康（手表写入） | 手表热量比器材估算准 |
| 桨频、桨数、功率、配速曲线 | 项目本地库 / CSV / JSON | HealthKit 没有划船功率类型 |
| 原始 1 Hz 采样 | 项目本地库 | 手表本地存一份；P1 再同步到手机 |

## 6. 技术方案（给 dsh）

### 6.1 共享 BLE 层

- 从 `MobiRowHealthBridge/RowerModel.swift` 抽出平台中立的 `RowerBLEClient`（CoreBluetooth，无 SwiftUI、无 SessionStore）：
  - `scan / connect / reconnect / disconnect`
  - 回调 `onSample(RowerSample)`、`onState(ConnectionState)`
  - 订阅 `2AD1`，可选 `2AD3` / `2ADA` / 电量
- iOS 与 watchOS 各自持有 UI 与存储；**不要在 watch 端复制一份解析逻辑**，用 `MobiRowerCore`。
- 现有 `RowerModel` 改为组合 `RowerBLEClient`，行为不变。

### 6.2 watchOS Target

- 新增 `MobiRowWatch` target（watchOS 10.0+，SwiftUI），依赖 `MobiRowerCore` 与共享 BLE 层。
- 三个界面：待命（连接状态 + 开始按钮）、实时（3 项大字 + 心率）、结束摘要。
- `HKWorkoutSession`：
  - `HKWorkoutConfiguration(activityType: .rowing, locationType: .indoor)`
  - `HKLiveWorkoutBuilder`，`dataSource = HKLiveWorkoutDataSource(...)`
  - 心率与活动能量由 builder 自动采集；**不要**再写器材的 kcal。
  - 距离：watchOS 11+ 用 `HKQuantityTypeIdentifier.distanceRowing`，每 10 秒写一条增量；watchOS 10 不写距离。
  - 结束：`endCollection` → `finishWorkout`，只保存一条。
- 自动开始：App 处于前台/待命时扫描；首帧运动数据触发 `startActivity`。App 被系统挂起后不保证自动开始，这一点写进说明。
- 自动收尾：连续 150 秒全零 → `WKInterfaceDevice.play(.notification)` + 确认页。

### 6.3 手机端策略

- 默认不再自动写 workout：`RowerModel.endSession()` 不再调用 `exportToHealth`。
- 设置里保留「没有手表时，由手机写入健康」，**默认关**；开启时沿用 Gate 3 的 `HealthKitWriter`。
- 不做“同时段去重查询”，因为默认只有一个写入方；如果以后双写，再加 `HKSampleQuery` 查重叠 workout。

### 6.4 存储与导出

- 手表端复用 `SessionStore`（SQLite，已在核心包）保存会话与 1 Hz 采样；`defaultURL` 在 watchOS 沙盒内。
- P1：用 `WatchConnectivity` 在结束后把会话 + 采样传给手机，手机合并进现有历史；传输前压缩为 JSON。
- `session.json`（P2）字段：`schema`、`session{id,start,end,duration,device,model,firmware}`、`summary{...}`、`samples[{t,cadence,power,speed,distance,pace,kcal}]`；单位写死，字段不随界面语言变化。

## 7. 验收标准

1. 拉第一桨后 3 秒内自动开始，手表出现心率。
2. 连续 30 分钟：解码失败 0、最大帧间隔 ≤ 1.5 秒。
3. 结束只产生**一条** workout，时长/距离/能量/心率齐全；手机不再新增第二条。
4. 手机能导出 CSV + JSON，字段与单位稳定；手表采样（P1）能在手机历史里看到。

## 8. 明确不做

- 调阻、电机控制、固件升级
- 课程、社区、排行榜、账号、云同步
- 拉力曲线、每桨功率波形（数据拿不到）
- 上架 App Store
- GymKit / MFi 认证（硬件不支持，软件无法模拟）

## 9. 三个决定（已按推荐默认值确认）

1. **Workout 所有权**：默认「手表写、手机不写（保留开关，默认关）」。
2. **自动开始 / 收尾**：默认「开」，设置里可关。
3. **范围**：代码天然兼容任意 FTMS 划船机，但文案只讲小莫，不把“通用”当卖点。

## 10. 里程碑与工期

| 阶段 | 内容 | 工期 |
|---|---|---|
| M1 | 共享 BLE 层 + watchOS target + 待命/实时/结束 + 一条 workout | 4–6 人日 |
| M1.1 | 拉桨自动开始 + 停桨自动收尾 | 1–2 人日 |
| M1.2 | 震动节奏 + 摘要页 | 2 人日 |
| M2 | WatchConnectivity 同步 + JSON 导出 | 2–3 人日 |

## 11. 风险

- **watchOS BLE 稳定性**：30 分钟不丢帧要在表上重测，不能拿 iOS 的数据代替。
- **签名**：watchOS App 也要装到表上，免费团队更折腾；先解决 Xcode 账号。
- **自动开始的边界**：App 被挂起后不会自动开始，需在 UI 上说清楚。
- **电量**：60 分钟 BLE + 运动会话约 15–20% 手表电量，可接受，但要在摘要里提示。
- **重复 workout**：只要手机端默认不写，就不会重复；不要同时开两个写入方。