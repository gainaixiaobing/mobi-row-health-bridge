import SwiftUI

struct WatchRootView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        Group {
            switch model.screen {
            case .standby: WatchStandbyView()
            case .live: WatchLiveView()
            case .summary: WatchSummaryView()
            }
        }
        .task { model.activate() }
        .alert("停桨 2.5 分钟", isPresented: $model.showStopPrompt) {
            Button("结束训练") { Task { await model.endWorkout() } }
            Button("继续", role: .cancel) { model.cancelStopPrompt() }
        } message: {
            Text("已经连续 2.5 分钟没有运动。要结束这次训练吗？")
        }
    }
}

struct WatchStandbyView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("小莫划船")
                    .font(.title3.weight(.semibold))
                HStack(spacing: 4) {
                    Image(systemName: statusSymbol).foregroundStyle(statusColor)
                    Text(statusText).font(.footnote).foregroundStyle(.secondary)
                }
                if model.ble.connection == .connected, let name = model.ble.connectedName {
                    Text(name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if let error = model.errorMessage {
                    Text(error).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }

                Button("开始") { model.startWorkoutFromButton() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.ble.connection != .connected)

                Text("拉第一桨会自动开始")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if model.ble.connection == .disconnected || model.ble.connection == .scanning {
                    Button("重新扫描") { model.rescan() }
                        .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
    }

    private var statusText: String {
        switch model.ble.bluetoothState {
        case .unauthorized: return "没有蓝牙权限"
        case .poweredOff: return "蓝牙已关闭"
        case .unsupported: return "不支持蓝牙"
        default: break
        }
        switch model.ble.connection {
        case .connected: return "已连接 · 等待第一桨"
        case .scanning: return "正在寻找划船机…"
        case .connecting: return "正在连接…"
        case .reconnecting: return "已断开 · 正在重连"
        case .disconnected: return "未连接"
        }
    }

    private var statusSymbol: String {
        switch model.ble.connection {
        case .connected: return "checkmark.circle.fill"
        case .scanning, .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .disconnected: return "bluetooth.slash"
        }
    }

    private var statusColor: Color {
        switch model.ble.connection {
        case .connected: return .teal
        case .scanning, .connecting, .reconnecting: return .orange
        case .disconnected: return .secondary
        }
    }
}

struct WatchLiveView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        let sample = model.ble.latestSample
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                    Text(model.heartRate.map(String.init) ?? "—")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("bpm").font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(sample?.isMoving == true ? "划行中" : "休息中")
                        .font(.caption2)
                        .foregroundStyle(sample?.isMoving == true ? .teal : .orange)
                }

                WatchBigMetric(label: "桨频", value: String(format: "%.1f", sample?.cadenceSpm ?? 0), unit: "spm")
                WatchBigMetric(label: "配速 /500m", value: watchPace(sample?.paceSecPer500m ?? 0), unit: "")
                WatchBigMetric(label: "功率", value: "\(sample?.powerW ?? 0)", unit: "W")

                HStack {
                    Text("时间 \(watchClock(sample?.durationS ?? 0))")
                    Spacer(minLength: 4)
                    Text("\(sample?.distanceM ?? 0) m")
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

                Button("结束") { Task { await model.endWorkout() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(model.isEndingWorkout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
    }
}

private struct WatchBigMetric: View {
    let label: String
    let value: String
    let unit: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 27, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            if !unit.isEmpty { Text(unit).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

struct WatchSummaryView: View {
    @EnvironmentObject private var model: WatchModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                Text("训练完成").font(.headline)
                if let summary = model.summary {
                    WatchSummaryRow(label: "时长", value: watchClock(summary.durationS))
                    WatchSummaryRow(label: "距离", value: "\(summary.distanceM) m")
                    WatchSummaryRow(label: "活动能量", value: String(format: "%.0f kcal", summary.activeEnergyKcal))
                    WatchSummaryRow(label: "平均心率", value: summary.averageHeartRate.map { "\($0) bpm" } ?? "—")
                    Label(summary.healthSaved ? "已写入「健康」" : "未写入「健康」",
                          systemImage: summary.healthSaved ? "heart.fill" : "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(summary.healthSaved ? .pink : .orange)
                }
                if let error = model.errorMessage {
                    Text(error).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Button("完成") { model.returnToStandby() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
    }
}

private struct WatchSummaryRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).font(.caption.weight(.semibold)).monospacedDigit()
        }
    }
}

private func watchClock(_ seconds: Int) -> String {
    let s = max(0, seconds)
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

private func watchPace(_ seconds: Int) -> String {
    guard seconds > 0 else { return "—" }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}
