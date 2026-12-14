# mobi-row-health-bridge · 小莫划船机 → Apple 健康

把小莫智能水阻划船机（莫比健身 / mobi sport）的每一次划船，接进 iPhone 的「健康」App。

官方 App 已经停服、双端下架，机身又没有可操作面板——不自己接一条链路，这台机器连「看见数据」都做不到。本项目在 Apple 平台上重建这条本地通路：**手机 / 电脑直连器械蓝牙，解析，落本机，写健康，全程不经过任何服务器。**

> 非官方项目，与莫比、小莫、小米均无关联；仅用于读取使用者本人自有设备的数据。

---

## 状态（2026-12）

| 部分 | 状态 |
|---|---|
| 协议侦察（Gate 0） | ⏳ 等待实机验证 |
| macOS 探头 `scripts/probe.swift` | ✅ 可运行：扫描 / 连接 / 打印 `FFE4` 通知 |
| iOS App | ⬜ 未开始 |
| HealthKit 写入 | ⬜ 未开始 |

## 设备

- 小莫智能划船机：2018 年 7 月小米众筹，标准版 2499 元（双叶桨），Pro 2699 元（三叶桨）
- 水阻 + 无极调阻：阻力由划速与水位决定，**没有电子档位**
- 机身没有可操作面板，时间 / 速度 / 桨频 / 拉力曲线都在 App 里
- 隐藏式 BLE：静止后静默省电，**拉一下把手才唤醒**（扫描前必须先拉）

## 工作原理（预期）

```
小莫划船机 ──BLE GATT（FFE0 服务 / FFE3 写 / FFE4 通知）──▶ iPhone / Mac
              AB 03 或 AB 04 帧，约 1 Hz                      │
                                                             ├─ 本地库：会话 + 1 Hz 采样
                                                             └─ HealthKit：划船训练 + 心率
```

## 路线图

| 门 | 内容 | 通过标准 |
|---|---|---|
| Gate 0 | `probe.swift` 确认服务与帧头 | 10 秒 ≥ 8 帧，数值随划动变化 |
| Gate 1 | Mac 上解析速度 / 桨频 / 桨数 / 距离 | 三项与体感一致 |
| Gate 2 | iOS 只读 MVP：连接、实时、历史、CSV | 连续 30 分钟不丢帧 |
| Gate 3 | `HKWorkout(.rowing)` + 心率 + 分段采样 | 健康里出现完整训练 |

**不做**：调阻（硬件没有）、跑步机电机控制、云端同步、账号体系。

## 快速开始

```bash
# 1. 先拉 3–5 下把手，让器械从静默状态醒来
# 2. 列出附近的 BLE 设备
swift scripts/probe.swift list

# 3. 按 UUID 或名称连接（macOS 的 UUID 每台主机不同）
swift scripts/probe.swift connect <UUID>
swift scripts/probe.swift connect name:小莫
```

首次运行会请求蓝牙权限：系统设置 → 隐私与安全性 → 蓝牙，允许终端（或运行环境）。

探头只订阅通知，**不写入任何特征**。

## 来源与致谢

- **OpenMOBI**（[q1ngyang/open-mobifitness](https://github.com/q1ngyang/open-mobifitness)，Apache-2.0）——莫比四族蓝牙协议、机型能力表与数据字段的逆向成果。本项目的协议知识来自它；Apple 平台实现是独立重写，不包含原厂 APK 或反编译产物。
- **mijia-bp-health-bridge**（[gainaixiaobing/mijia-bp-health-bridge](https://github.com/gainaixiaobing/mijia-bp-health-bridge)）——「设备直连、本机处理、写系统健康」的架构参照。
- nRF Connect —— 现场侦察工具。

完整归属见 [NOTICE](NOTICE)。

## 隐私

- 设备 MAC / UUID 不入库；本机信息写在 `device.local.md`（已 gitignore）。
- 数据只进本机与健康 App，不上传，不含统计 SDK。

## License

Apache-2.0，见 [LICENSE](LICENSE)。衍生自 OpenMOBI 的协议研究，保留其归属声明。