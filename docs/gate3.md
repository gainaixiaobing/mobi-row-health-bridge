# Gate 3 · 写入 Apple 健康

2026-12-14 · 状态：**已签名安装、已启动；待真机授权验证**

> **Gate 4 v1 起（2026-12-14）**：手机默认**不再**自动写 workout；详情页的「写入「健康」」也默认收起。
> 需要没有手表时由手机写：到 App「设置」打开「没有手表时，由手机写入「健康」」。有手表时由手表 `HKWorkoutSession` 写一条。

上一道门：[Gate 2 · iOS 只读 MVP](gate2.md)。协议见 [protocol-notes.md](protocol-notes.md)。

## 0. 结论

结束的每一轮划船，都可以写成一条「健康」里的**室内划船训练**：类型、开始/结束、时长、活动能量、距离（iOS 18+）。

只写摘要，不写 1 Hz 曲线——曲线留在本机 SQLite 与 CSV，健康 App 不需要秒级数据。

## 1. 交付物

| 路径 | 内容 |
|---|---|
| `MobiRowerCore/Sources/MobiRowerCore/WorkoutSummary.swift` | 纯数据的 `RowingWorkoutSummary` + `RowingWorkout.summary(...)`，不依赖 HealthKit，可单测 |
| `MobiRowerCore/Sources/MobiRowerCore/SessionStore.swift` | 新增 `health_exports` 表与 `healthExport / markHealthExported / removeHealthExport` |
| `MobiRowHealthBridge/HealthKitWriter.swift` | 权限申请与 `HKWorkout` 写入 |
| `MobiRowHealthBridge/RowerModel.swift` | `exportToHealth`；结束会话时在已授权前提下自动写 |
| `MobiRowHealthBridge/HistoryView.swift` | 详情页「写入「健康」」按钮与「已写入」状态 |
| `MobiRowHealthBridge/MobiRowHealthBridge.entitlements` | `com.apple.developer.healthkit` |
| `MobiRowHealthBridge/Info.plist` | HealthKit 用途说明 |

## 2. 写入规则

- **类型**：`HKWorkoutActivityType.rowing`，`HKMetadataKeyIndoorWorkout = true`，品牌名写 `deviceName`。
- **时间**：`startedAt` → `endedAt`；若 `endedAt` 早于最后一条采样，取最后采样时间。
- **时长**：墙钟时长（含休息），不是设备侧有效时长。
- **能量**：设备给出的 `kcal`。
- **距离**：`distanceRowing` 在 iOS 18 才有；iOS 17 上不写距离，避免申请一个不存在的类型。
- **心率**：本机没有传感器，暂不写；将来接 `180D` 胸带再补。
- **不读**：`requestAuthorization(toShare:read: [])`，不申请任何读取权限。

## 3. 去重

`health_exports(session_id PRIMARY KEY, workout_uuid, exported_at)`：

- 一条会话最多一行；写完就把 HealthKit 返回的 `workout.uuid` 记下来；
- 详情页据此显示「已写入」；
- 删除会话时级联删除这行；
- 重复点按钮不会重复写（已存在直接返回）。

## 4. 权限与自动写入

- 首次写入必须由用户在详情页点「写入「健康」」，弹系统授权；
- 之后的「结束本轮」如果已经授权，会**静默**自动写，不再弹窗；
- 没授权时自动写入直接跳过，不打扰用户。

## 5. 验证记录

```bash
swift test --package-path MobiRowerCore --disable-sandbox \
  --scratch-path .build/swift-test --cache-path .build/swift-cache --manifest-cache local
# 39 tests, 0 failures（新增 WorkoutSummary 5 + HealthExport 4）

xcodebuild -project MobiRowHealthBridge.xcodeproj -scheme MobiRowHealthBridge \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
# ** BUILD SUCCEEDED **
```

**真机签名 / 安装（2026-12-14 22:39）**：Apple ID 登录后，`xcodebuild -allowProvisioningUpdates -allowProvisioningDeviceRegistration` 用 Personal Team（`S5Z9B3C8TN`）签名成功（entitlements 含 `com.apple.developer.healthkit`）。`devicectl device install app` 安装、`devicectl device process launch` 启动都成功，截图确认进入「划船」扫描页。

**尚未做**：真机上授权、写一条训练、在健康 App 里核对。（划船机休眠，按用户要求明天再测。）

## 6. 真机验收步骤

1. 已登录 Apple ID、已安装到 iPhone 13（2026-12-14）；健康 App 的授权和核对待做。
2. 完成一轮划船 → 结束本轮 → 历史 → 详情 → 点「写入「健康」」→ 允许写入训练。
3. 打开健康 App → 浏览 → 活动 → 训练，确认出现一条「划船」，时长/能量/距离与详情页一致。
4. 回到 App，详情页应显示「已写入「健康」」；再点不会重复写入。
5. 之后再划一轮并结束（已授权），应自动出现，无需手动点。

## 7. 已知限制

- 在健康 App 里删掉训练后，本 App 不会自动重写；需要后续加「重新写入」（先 `removeHealthExport` 再写）。
- `duration` 是墙钟时长，休息时间也计入；健康 App 的圆环按它计算。
- 能量与距离都是设备估算值，不是标定结果。
- iOS 17 上不写距离；iOS 18+ 才有 `distanceRowing`。
- 尚未写心率样本；等 180D 支持再一起做。