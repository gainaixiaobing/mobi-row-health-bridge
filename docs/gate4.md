# Gate 4 · watchOS M1 软件骨架

2026-12-14 · 状态：**M1 软件骨架完成、编译通过；手表真机连接未成功（没有 Developer Mode 入口），未装表、未做真机验收**

上一道门：[Gate 3 · 写入 Apple 健康](gate3.md)。范围与决定：[docs/vision.md](vision.md)。

## 0. 本轮的边界

按 [vision.md](vision.md) 的推荐默认方案执行：**有手表时训练归手表；手机默认不写 workout**；自动开始/收尾默认开。
本轮只做软件：共享 BLE 层 + watchOS target + 三个界面 + 一条 `HKWorkoutSession` 的代码路径；
**没有** Apple Watch 上的运行/授权/30 分钟验收（硬件实测留到后面）。

## 1. 交付物

| 路径 | 内容 |
|---|---|
| `MobiRowerCore/Sources/MobiRowerCore/RowerBLEClient.swift` | 平台中立共享 CoreBluetooth：`scan / connect / reconnect / disconnect`、`onSample`、`onState`；订阅 2AD1 / 2AD3 / 2ADA，读电量 |
| `MobiRowHealthBridge/RowerModel.swift` | iOS 改为组合 `RowerBLEClient`；删除重复的中央管理器代码；对 View 暴露的接口不变 |
| `MobiRowWatch/` | watchOS 10+ SwiftUI 三屏：待命 / 实时 / 结束摘要；`WatchModel` + HKWorkoutSession |
| `MobiRowWatch/Info.plist` / `.entitlements` | HealthKit、蓝牙用途说明；`WKBackgroundModes = workout-processing` |
| `MobiRowHealthBridge/AppSettings.swift` / `SettingsView.swift` | 设置 tab，默认关闭「没有手表时，由手机写入「健康」」 |
| `project.yml` → `MobiRowWatch` / `MobiRowerCoreWatch` | watchOS 应用 target 与它的共享核心静态库 target |

## 2. 共享 BLE 层

- `RowerBLEClient` 在 `MobiRowerCore` 里，不依赖 SwiftUI / SessionStore；iOS 与 watchOS 都 import 同一份 `MobiRowerCore`。
- API：`startScanning()`, `stopScanning()`, `connect(to:)`, `disconnect()`；回调 `onSample(RowerSample)` 与 `onState(RowerConnectionState)`；同时是 `ObservableObject`，带 `connection / discovered / connectedName / batteryPercent / diagnostics / latestSample / notice`。
- 原有行为保留：30 秒扫描超时、10 秒连接超时、断线 1.5 秒后自动重连（同时 scan）、重扫前 `cancelPeripheralConnection`、`withServices: [1826]`、`didConnect` 里 `stopScan()`。
- 只读边界不变：没有 `writeValue` / `writeWithoutResponse`，不构造 `2AD9` / `880F` / `88FF`，不碰 `FE59`。

## 3. watchOS 界面与训练流程

### 待命

- App 启动自动扫描；**发现第一台候选就自动连接**（watch 场景通常只有一台划船机）。
- 显示蓝牙/连接状态、设备名、错误提示；连接后「开始」按钮可用。
- 「开始」= 手动开一轮并启动 `HKWorkoutSession`；不点也可以——**第一帧 `cadenceSpm > 0 || powerW > 0` 会自动开一轮**（与 iOS 的 `RowingRecorder` 共用同一套状态机）。
- 扫描超时或断开可点「重新扫描」。

### 实时

- 三类大字：**桨频 spm / 配速 `/500m` / 功率 W**；顶部是**心率 bpm**（来自 Watch 传感器，`HKLiveWorkoutBuilder.statistics(for: .heartRate)`）。
- 小字显示时间（`duration_s` 设备侧）与距离（`distanceM`）；状态「划行中 / 休息中」。
- 「结束」按钮手动结束本轮。
- 连续 150 秒无运动（`isMoving == false`）→ `WKInterfaceDevice.play(.notification)` + 「结束训练 / 继续」确认（不自动结束）。

### 结束摘要

- 时长 / 距离 / 活动能量 / 平均心率 / 「已写入「健康」」状态；「完成」回到待命。
- 时长来自 `RowingSession.durationS`（设备侧有效时长），距离来自本地会话；活动能量与平均心率来自 HealthKit builder。
- **不把机身的 `kcal` 写进 Health**：活动能量与心率由 builder 自己的 `HKLiveWorkoutDataSource` 采集。

## 4. HKWorkoutSession 细节（M1）

- `HKWorkoutConfiguration.activityType = .rowing`，`locationType = .indoor`。
- `HKWorkoutSession` + `session.associatedWorkoutBuilder()`；`HKLiveWorkoutDataSource` 显式采集心率、活动能量。
- 授权：`requestAuthorization(toShare: [workout, heartRate, activeEnergy, distanceRowing(11+)], read: [heartRate])`；未授权时显示错误，不写 HealthKit。
- 距离：**watchOS 11+** 用 `HKQuantityTypeIdentifier.distanceRowing`，每当 10 秒到点把 `distanceM` 的增量写成 `HKQuantitySample` 经 `builder.addSamples` 加入；**watchOS 10 不写距离**（已在 dataSource 显式 disable，防双层写入）。
- 结束：`session.end()` → `builder.endCollection(at:)` → `builder.finishWorkout()`；只产生这一条 workout。
- App 被系统挂起后不能保证自动开始（同 vision 说明）。
- 没有做 WatchConnectivity 同步、没有 `session.json`、没有 P1（不同步手表采样到手机）。

## 5. 手机端默认不写 workout

- `RowerModel.endSession()` 默认不再调用 `exportToHealth(...)`；只有 `UserDefaults` 的 `phoneHealthExportEnabled == true` 才做自动导出。
- 新增「设置」tab 的开关「没有手表时，由手机写入「健康」」，默认关；历史详情页的「写入「健康」」按钮也按这个开关门控。
- 打开后才沿用 Gate 3 的 `HealthKitWriter` 与 `health_exports` 去重表。
- 默认值：无手表场景需要用户亲自打开；有手表时手机不产生第二条 workout。没有「同时段去重查询」。

## 6. 验证记录

```bash
swift test --package-path MobiRowerCore --disable-sandbox \
  --scratch-path .build/swift-test --cache-path .build/swift-cache --manifest-cache local
# Executed 39 tests, with 0 failures

xcodebuild -project MobiRowHealthBridge.xcodeproj -scheme MobiRowHealthBridge \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
# ** BUILD SUCCEEDED **

xcodebuild -project MobiRowHealthBridge.xcodeproj -scheme MobiRowWatch \
  -configuration Debug -destination 'generic/platform=watchOS' \
  -derivedDataPath .build/WatchData CODE_SIGNING_ALLOWED=NO build
# ** BUILD SUCCEEDED **
```

另：2026-12-14 22:39 已用登录后的 Apple ID（Personal Team S5Z9B3C8TN）完成 iPhone 的签名、安装、启动（Gate 2/3 的 App）；22:49 已把 Gate 4 重构后的手机版本重新签名、安装并启动到 iPhone 13，截图确认底部新增「设置」tab。还没有装 Apple Watch。

**没有验证**：watchOS App 装到 Apple Watch、真机授权、一条 workout、心率显示、150 秒自动收尾、watchOS 11+ 距离增量、自动开始的 3 秒标准。

## 7. 已知限制 / 下一步

- watchOS App 没有实际跑过；它只过了 generic watchOS 编译。
- 还没有把 `MobiRowWatch` embed 进 iOS App（XcodeGen 的 watch 嵌入转发未做）；现在用独立 `MobiRowWatch` scheme 编译。
- `RowingRecorder` 的 epoch 切分（设备计数回零后下一帧运动）可能让本地 store 变成两条，但 M1 的 HKWorkoutSession 仍保持一条（没有按 epoch 重启）；后续按真机结果决定。
- 下一轮（真机）：把 watchOS 目标签名装表 → 打开 HealthKit 权限 → 拉第一桨看 3 秒内自动开始、心率出现 → 30 分钟看最大帧间隔 → 结束确认一条 workout；然后做 M1.2（节奏/摘要）→ P1（WatchConnectivity 同步）。
- `docs/vision.md` 的三个默认决定已确认（用户 2026-12-14 同意按推荐方案继续）。
## 8. 2026-12-14 晚 · Apple Watch 真机连接尝试（未成功，暂停）

用户把 Apple Watch 放上磁力充电线并确认 Xcode 账号已登录后，尝试给 `MobiRowWatch` 装表。**最终停在 Xcode ↔ Apple Watch 的配对 / Developer Mode 入口，今天没有继续。**

已确认：

- 手表：**Apple Watch Series 8（45 毫米，GPS + 蜂窝网络），watchOS 26.6.1（23U95）**，型号 MNK83CH/A。版本是从 iPhone 镜像中的 Watch App → 关于本机读到的。
- iPhone 13：iOS 27.2.1，开发者模式 Enabled；Device Hub 中 Transport 为 wired。
- Mac：Xcode 27.2；Wi‑Fi（en0）已连（192.168.3.181），Device Hub 正常显示 iPhone 13。
- `xcrun xcdevice list` 和 `xcrun devicectl list devices` 始终只有 iPhone 13 与 My Mac，**没有 Apple Watch**。
- macOS USB 只能看到 **Apple Watch Magnetic Charging Cable**（磁力充电线）；Apple Watch 不走 USB 数据通道。

尝试过：

1. Device Hub → Add Device → **Pair Nearby Device…** 多次（含结束旧 DeviceHub 进程并重启），始终停在 **“Waiting to pair.”**。
2. 手表本机 **设置 → 隐私与安全性** 没有「开发者模式」；用户确认是在手表自己的设置里找的。按 watchOS 26 的已知坑试过重启手表、强制退出「设置」再打开；用户反馈仍没有。
3. Device Hub 曾通过 iPhone 的 Wi‑Fi 代理在日志里发现手表 NearbyInfo，并出现 `kAMDPasswordProtectedError`；之后仍未列出手表，也没有等到 Xcode 的 “Enable Developer Mode” 提示。
4. 没走到：打开 Developer Mode → watchOS 安装 → HealthKit 授权 → 实机一条 workout。

结论：**Gate 4 M1 的代码与编译状态不变；watch 真机验收的当前阻塞是“Xcode 未完成配对，watchOS 26.6.1 设置里看不到 Developer Mode”。** 2026-12-14 晚由用户决定本次先停。

下一步（另开时间）：

- 再查 Xcode 27.2 + watchOS 26.6.1 的 `Developer Mode` 隐藏问题 / 苹果开发者论坛相关反馈；确认这块 Series 8 是否可以升级到 watchOS 27（新的配对流程）。
- 若本机连接仍失败，可评估 TestFlight 等不需要本机 Developer Mode 的装表路径，或等 Xcode 更新。
- 期间不要继续长时间尝试；这一晚只改文档，没有改源码。
