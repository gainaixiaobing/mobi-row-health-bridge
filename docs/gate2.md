# Gate 2 · iOS 只读 MVP

2026-12-14 · 状态：**实现完成，待「连续 30 分钟不丢帧」实机验收**

上一道门：[Gate 0 / Gate 1 实测报告](gate0-report.md)。协议细节见 [protocol-notes.md](protocol-notes.md)。


## 0. 结论

README 路线图里 Gate 2 是下一道门：iOS 只读 MVP，包含**连接、实时、历史、CSV**。

本轮已把它做成一个只读 **iOS-only App**（iOS 17+，iPhone，`TARGETED_DEVICE_FAMILY=1`，SDKROOT `iphoneos`）与一个可单测的 Swift 核心包。工程里已经移除 Mac Catalyst 支持，不是 Mac App。已经通过：

- `MobiRowerCore` 的 30 项单元测试（0 失败）；
- `xcodebuild` 的 generic iOS 构建（`BUILD SUCCEEDED`）；
- 曾在**临时** Mac Catalyst 构建上连真机 `MB-MRH-<DEVICE_SUFFIX>` 做过一次连接 / 实时 / 落库 / 历史 / CSV 冒烟（同一份 CoreBluetooth 代码）；那是验证手段，**不是交付物，现已从工程中移除**。

**还不算过了 Gate 2**：2026-12-14 晚间已登录 Xcode 的 Apple ID、完成带签名构建并安装/启动到 iPhone 13；
但还没有跑完「连续 30 分钟不丢帧」的实机验收。验收步骤见文末。

## 1. 交付物

| 路径 | 内容 |
|---|---|
| `MobiRowerCore/` | Swift Package + 30 项 XCTest：`2AD1` 解码、会话状态机、SQLite 本地库、CSV 导出 |
| `MobiRowHealthBridge/` | SwiftUI iOS App：`RowerModel`（CoreBluetooth）、实时页、历史列表 / 详情（Swift Charts）、CSV ShareLink |
| `project.yml` | XcodeGen 2.49.1 唯一工程源；`MobiRowHealthBridge.xcodeproj` 由 `xcodegen generate` 生成、不入库 |
| `scripts/mock_rower.swift` | 开发自测用的伪 FTMS 广播器（非验收依据） |

App 通过本地 Swift Package 引用 `MobiRowerCore`，核心包配置只由 `MobiRowerCore/Package.swift` 定义（同一份源码既供 `swift test` 也供 App 构建，不再在工程里维护重复的静态库目标）。

App 设置：Bundle ID `com.gainaixiaobing.mobirowhealthbridge`，显示名「小莫划船机」，最低 iOS 17，
`NSBluetoothAlwaysUsageDescription` 已填写，`UIBackgroundModes = bluetooth-central`。

## 2. 会话状态机（产品规则 v1）

这些规则在 `RowingRecorder` 中，由 `RowingRecorderTests` 覆盖：

| 情境 | 行为 |
|---|---|
| 没有会话，收到 `cadenceSpm > 0` 或 `powerW > 0` 的帧 | 自动开一轮（`started`）；第一帧立刻落库 |
| 没有会话，只收到静止帧 | 不开始；`ignored` |
| 会话进行中，收到任意 `2AD1` 通知 | 每条都写进 `samples`（含静止零桨频帧）；不做节流 |
| 桨频 = 0（休息） | 状态显示「休息中」，**不结束**会话，继续按通知逐条存 |
| BLE 断开 | 状态「已断开 · 等待重连」；活跃会话保留，不结轮 |
| 重连后收到与上一条完全相同的帧 | 丢一次，不重复入库（`skippedReplay`）；重复的旧值一直跳过，直到出现新值 |
| 重连且设备累计时长 / 距离 / 桨数 / 热量继续增长 | 续同一轮（不新开会话） |
| 设备累计计数回退（常见于设备休息后清零） | **零帧不结束会话**：记下 epoch 边界后仍留在当前轮、继续存 1 Hz 帧；等出现下一帧运动数据，才把旧轮结束（结束时间取清零前最后一条采样的时间）并新开一轮 |
| 设备累计计数回退且该帧已经在运动 | 旧轮关闭（结束于上一条采样时间），这一帧开新轮 |
| 用户点「结束本轮」 | `endedAt = 现在`，该轮不再进采样；之后等待下一次计数归零或手动「开始新会话」才会再自动开轮 |
| 用户点「开始新会话」 | 立即建一轮（可暂无运动）；此后收到的帧都归它，直到再次结束 |
| 上次 App 进程被杀死留下未结束的会话 | App 启动时 `closeUnfinishedSessions()`：把 `ended_at` 设为该轮最后一条 `recorded_at`（没有采样则用 `started_at`）；不尝试跨进程续录 |

几个刻意的口径：

- **累计值基线（schema v3）**：会话第一条采样落库时记录 `baseline_duration_s / baseline_distance_m / baseline_strokes / baseline_kcal`；`duration_s / distance_m / strokes / kcal` 存的是「本轮最大累计值 − 接入基线」的增量。中途接入时，器械之前已经累计的距离 / 热量不会整段算进本轮，写进「健康」的距离 / 能量也按增量计算；旧库迁移时基线补 0，历史总数保持不变；
- **时长**：`duration_s` 是设备侧有效运动时间的本轮增量（本轮 `samples.duration_s` 最大值减基线），不是 App 连接时长；
- `elapsed_s` 是从该轮 `startedAt` 到收到该帧的墙钟秒数（用于 CSV / 图表横轴）；
- 平均桨频 / 平均功率是**全部**已存 1 Hz 帧（含静止帧）的算术平均，另存了最高桨频 / 最高功率；
- “不丢帧”的诊断口径见 `LiveView` 的数据诊断：`收到 2AD1 帧 / 解码失败 / 最大帧间隔 / >2.5 s 的间隔`。

## 3. 本地库与 CSV

SQLite 默认位置：`Application Support/MobiRowHealthBridge/rowing.sqlite`（App 沙盒内，不上传）。

- `sessions`：`id`, `started_at`, `ended_at`, `device_name`, `duration_s`, `distance_m`, `strokes`, `kcal`, `sample_count`, `avg_cadence_spm`, `peak_cadence_spm`, `avg_power_w`, `peak_power_w`, `baseline_duration_s`, `baseline_distance_m`, `baseline_strokes`, `baseline_kcal`（`PRAGMA user_version = 3`）；
- `samples`：`id`, `session_id`, `recorded_at`, `elapsed_s`, `cadence_spm`, `strokes`, `distance_m`, `pace_s_per_500m`, `speed_mps`, `power_w`, `kcal`, `duration_s`, `heart_rate_bpm`（Gate 2 恒为 NULL；CSV 保留设备原始累计值，会话摘要按基线取增量）；
- `sessions` 的汇总每次 append 后由 SQL 重新计算，`samples → sessions` 外键级联删除；旧 v2 库打开时自动 `ALTER TABLE` 补基线列并升到 v3；
- 历史详情页的「导出 CSV」用 `ShareLink` 分享临时目录中的 UTF-8 CSV，文件名 `mobirow-YYYY-MM-DD-HHmm-<id8>.csv`。

CSV 表头（字段 + 单位写死）：

```text
session_id,recorded_at_utc,elapsed_s,duration_s,cadence_spm,strokes,distance_m,pace_s_per_500m,speed_mps,power_w,kcal,heart_rate_bpm
```

`recorded_at_utc` 为 ISO 8601 UTC；`heart_rate_bpm` 当前留空。

## 4. 只读边界

- 源码中**没有任何 `writeValue` 调用**；只做 scan → connect → discoverServices / discoverCharacteristics → setNotifyValue / readValue。
- 订阅 `1826` 的 `2AD1`（唯一运动数据源，约 1 Hz、25 字节）与 `2AD3` / `2ADA`（只读状态通知，不做语义推断）；读 `180F/2A19` 电量。
- 不写 `2AD9`、`880F`、`88FF`，不碰 `FE59`。
- 没有网络代码、统计 SDK、账号体系或上传。

## 5. 验证记录

### 5.1 单测

```bash
swift test --package-path MobiRowerCore \
  --disable-sandbox --scratch-path .build/swift-test \
  --cache-path .build/swift-cache --manifest-cache local
```

结果：**46 tests, 0 failures**（RowerFrame 11、RowingRecorder 12、SessionStore 8、WorkoutSummary 7、CSVExporter 4、HealthExport 4；GitHub Actions 运行同一命令）。

### 5.2 构建

```bash
xcodebuild -project MobiRowHealthBridge.xcodeproj -scheme MobiRowHealthBridge \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

结果：`** BUILD SUCCEEDED **`。

> 交付物是 iOS-only：`project.yml` 与生成的 xcodeproj 里 `SUPPORTS_MACCATALYST = NO`，platform 只有 iOS（SDKROOT iphoneos，TARGETED_DEVICE_FAMILY=1）。
> 验证期间曾临时开启 Mac Catalyst 在真机上做 CoreBluetooth 冒烟；**验证完已把它移除**，不要把它当作交付 App。

> **iPhone 安装已通过（2026-12-14）**：Xcode 的 Apple ID 已登录，`xcodebuild -allowProvisioningUpdates` 签名成功，`devicectl device install app` 并启动成功；仍待 30 分钟实机验收。

> 本机 DSH 环境里 Swift 的微距插件子进程会被宿主沙箱拦住（`swift-plugin-server produced malformed response`），
> 因此 `project.yml` 的 `OTHER_SWIFT_FLAGS` 加了 `-disable-sandbox`；普通 Xcode 环境不需要它。
> SwiftPM 缓存也需指到 `.build`（上面的命令已写）。

### 5.3 临时 Mac 侧 CoreBluetooth 冒烟（不是 iOS 验收）

2026-12-14 21:36–21:47，在**临时** Mac Catalyst 构建上连接真实 `MB-MRH-<DEVICE_SUFFIX>`（广播名 / 电量 36% 与 Gate 0 一致；该 Catalyst 支持现已移除）：

- 扫描 → 选中 → 连接 → 发现 1826 服务 → 订阅 2AD1 → 收到约 1 Hz 的 25 字节帧；
- 实时页显示桨频、配速、功率、桨数、热量、速度、时长、距离；
- 数据写入 `Application Support/MobiRowHealthBridge/rowing.sqlite`；历史列表、详情图表、CSV 都能打开；
- 数据诊断曾显示：收到 72 帧、**解码失败 0**、**最大帧间隔 1.1 s**、>2.5 s 间隔 0 次；
- 期间观察到设备在休息一段时间后会把累计计数清零：第一版逻辑把「计数回退」当成立即结束会话。
  已按交接要求改为「**零帧不结束会话**；下一次出现运动帧才切新轮」，并补了对应单测。
- 修复后的真实验证：`<SESSION_ID_A>` 从 21:40:38 开始，21:41:26 已收 72 帧（解码失败 0、最大帧间隔 1.1 s）；
  随后设备把 `duration_s` / `distance_m` / `strokes` 清零，该会话仍保持 ACTIVE，`sample_count` 从 57 继续增到 139（新增的全是零帧），
  `duration_s` 的会话最大值保持 35 s；直到 21:42:56 重启 App 时由 `closeUnfinishedSessions` 结束（139 条采样）。
- 一次完整采样：`session <SESSION_ID_B>` 从 21:36:53 到 21:38:39，**107 条采样 / 106 秒墙钟**，时长 52 s、距离 85 m、桨数 19、热量 4 kcal（连续 1 Hz，无缺帧）；
- 导出验证：`mobirow-2026-12-14-2136.csv` 共 56 行（1 行表头 + 55 行），列数为 12，内容与 `samples` 对应。

### 5.4 独立审查后的修复（均在最终 iOS 构建前）

- 重连去重不再只比最后一条：用本会话 `seenCounters` 拦截任意已见旧帧，避免旧帧回放被误判为计数回退（新增回归单测）；
- 重扫前 `cancelPeripheralConnection` 取消挂起的连接；新增 10 秒连接超时与「取消并重新扫描」按钮；
- 扫描改为 `withServices: [1826]`（后台可发现），`didConnect` 里补 `central.stopScan()`；
- 解码拒绝 flags 保留位（bit 13–15）；
- `append` 的 INSERT + 汇总 UPDATE 包进同一 SQLite 事务，启动时 `closeUnfinishedSessions` 重算汇总；新增回滚单测；
- 扫描 / 重连 / 断开状态仍能看到进行中的会话与「结束本轮」入口。

### 5.5 2026-12-26 工程性修订（非真机验收）

- 敏感信息脱敏为占位符（设备后缀、序列号、Team ID、UDID、局域网 IP），`.gitignore` 修正为 `*.pem` / `*.log` 并补证书、签名、`.env.*`、`*.local.*` 等模式；
- 会话累计值引入接入基线（schema v3：`baseline_*` 四列，旧库自动迁移并保持旧数据总数不变），会话摘要与 Health 导出改为增量；
- `RowerFrame` 改为按 FTMS flags 字段解析（不再前置要求恰好 25 字节；bit7 阻力等级按规范 1 字节），修正 `protocol-notes.md` 中 bit4/bit6/bit7 的字段标签，本机已解码字段数值不变；
- 新增 `.github/workflows/core-tests.yml` 在 macOS runner 跑核心包测试；`MobiRowHealthBridge.xcodeproj` 不再入库，工程由 `project.yml` 生成，核心包仅由 `MobiRowerCore/Package.swift` 定义并被 App 以本地 Swift Package 引用；
- 本地验证：`swift test --package-path MobiRowerCore`（46 tests, 0 failures）、generic iOS / watchOS `xcodebuild ... CODE_SIGNING_ALLOWED=NO build` 均 `BUILD SUCCEEDED`；
- **真机验收未做**：Gate 2 / Gate 3 / Gate 4 状态不变，项目仍处于冻结状态。

### 5.6 尚未完成

- **iPhone 真机安装**：✅ 2026-12-14 22:39 完成。登录 Apple ID 后 `xcodebuild -allowProvisioningUpdates -allowProvisioningDeviceRegistration` 用 Personal Team（`<PERSONAL_TEAM_ID>`）签名成功；已用 `devicectl device install app` 安装并 `devicectl device process launch` 启动到 iPhone 13；截图确认进入「划船」扫描页。划船机当时休眠，未发现设备 → 按用户要求明天再测。
- **连续 30 分钟不丢帧**：还没跑（上述只是分钟级实机冒烟）；因此 Gate 2 状态保持 🟡。
- 没在 iPhone 上看后台 / 锁屏时 BLE 是否常驻；`bluetooth-central` 已配置但没有长时间验证。
- 2AD3 / 2ADA 的状态语义、型号 ID 9 的市场名，仍未验证。
- HealthKit 属于 Gate 3，本轮没有写。

## 6. 接下来怎么做（iOS 验收）

1. Xcode 的 Apple ID 已登录（2026-12-14）。先在仓库根目录执行 `xcodegen generate` 生成 `MobiRowHealthBridge.xcodeproj`，再打开它并选已连接的 iPhone 13。
2. Run 前在 `project.yml` 把 `<PERSONAL_TEAM_ID>` 换成自己的 Team（或在 Xcode 的 Signing & Capabilities 里选择）。首次启动允许蓝牙。
3. 拉 3–5 下把手 → App 点「扫描划船机」→ 点 `MB-MRH-<DEVICE_SUFFIX>` → 开始划。
4. 连续划 30 分钟：在「数据诊断」看 `解码失败` 是否为 0、最大帧间隔是否 ~1 秒、`>2.5 s 的间隔` 是否为 0。
   （该诊断从 App 启动起累计；要单独测 30 分钟，先重启 App 再连。）
5. 结束后到「历史」核对：时长 = 设备侧时长的本轮增量（首条采样之后）；采样数 ≈ 墙钟秒数（含静止帧）；点进详情 → 导出 CSV。
6. 过了第 4 步，才把 README 的 Gate 2 改成 ✅；之后进 Gate 3（`HKWorkout(.rowing)` + 可选 180D 心率）。

## 7. 已知限制 / 设计取舍

- app 进程被强制杀死：下次启动会把未结束会话按最后采样时间关闭，不能跨进程续录（正常 BLE 断线不受影响，可续）；
- 历史详情是打开页面时的快照（拉一下刷新）；实时页会持续刷新；
- 设备的平均功率 / 热量是机身估算，不是标定功率计；不拿 MET 重算覆盖；
- `RowingRecorder` 以设备累计计数是否回退来判断 epoch；若只是固件短时间抖动导致单字段回退，会被当成新 epoch（当前未发现）；
- `maxFrameGap` 是 App 进程内累计值，不按 session 清零；验收前重启 App 即可。