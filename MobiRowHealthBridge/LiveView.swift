import SwiftUI
import CoreBluetooth
import UIKit
import MobiRowerCore

struct LiveView: View {
    @EnvironmentObject private var model: RowerModel
    @Environment(\.openURL) private var openURL
    @State private var showEndConfirmation = false
    @State private var showDiagnostics = false

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let notice = model.notice {
                    NoticeBanner(text: notice) { model.dismissNotice() }
                }
                content
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("划船")
        .navigationBarTitleDisplayMode(.large)
        .task { model.startInitialScanIfNeeded() }
        .confirmationDialog("结束本轮划船？", isPresented: $showEndConfirmation, titleVisibility: .visible) {
            Button("结束并保存", role: .destructive) { model.endSession() }
            Button("继续划", role: .cancel) {}
        } message: {
            Text("已记录的 \(model.activeSession?.sampleCount ?? 0) 条采样会保存在本机，可在「历史」里导出 CSV。")
        }
    }

    // MARK: - Content switch

    @ViewBuilder private var content: some View {
        switch model.bluetoothState {
        case .unauthorized:
            permissionCard
        case .poweredOff:
            bluetoothOffCard
        case .unsupported:
            unsupportedCard
        case .unknown:
            initializingCard
        default:
            connectionContent
        }
    }

    @ViewBuilder private var connectionContent: some View {
        switch model.connection {
        case .connected:
            connectedHeader
            sessionArea
            diagnosticsCard
            tipsCard
        case .reconnecting:
            reconnectingCard
            sessionArea
            diagnosticsCard
            tipsCard
        case .scanning:
            if model.activeSession != nil { sessionArea }
            scanningCard
            tipsCard
        case .connecting:
            if model.activeSession != nil { sessionArea }
            connectingCard
            tipsCard
        case .disconnected:
            if model.activeSession != nil { sessionArea }
            disconnectedCard
            tipsCard
        }
    }

    // MARK: - Header states

    private var connectedHeader: some View {
        SurfaceCard {
            HStack(spacing: 12) {
                Image(systemName: "bluetooth")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.teal)
                    .frame(width: 42, height: 42)
                    .background(Color.teal.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.connectedName ?? "小莫划船机")
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text("已连接")
                        if let battery = model.batteryPercent {
                            Text("· 电量 \(battery)%")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let since = model.connectedSince {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(RowerFormat.clock(max(0, Int(context.date.timeIntervalSince(since)))))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var scanningCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在寻找划船机…").font(.headline)
                    Spacer()
                }
                Text("先拉 3–5 下把手，把静默的器械唤醒；它一广播就会出现。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if model.discovered.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "wave.3.right")
                        Text("还没看到设备，继续等一会…")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                } else {
                    Divider()
                    VStack(spacing: 2) {
                        ForEach(model.discovered) { device in
                            Button { model.connect(to: device) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "wave.3.right")
                                        .foregroundStyle(.teal)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(device.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text("点击连接")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(device.rssi) dBm")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button("停止扫描") { model.stopScanning() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
        }
    }

    private var connectingCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在连接…").font(.headline)
                }
                Text(model.connectingName ?? "小莫划船机")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("若一直停在这里，拉一下把手让器械重新广播。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("取消并重新扫描") { model.startScanning() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var reconnectingCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("连接已断开，正在重连").font(.headline)
                }
                Text("静止约 20 秒会断链。拉一下把手唤醒它，App 会自动接上；本轮会话不会结束。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("停止重连并重新扫描") { model.startScanning() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var disconnectedCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("连接划船机", systemImage: "bluetooth")
                    .font(.title3.weight(.semibold))
                Text("先拉 3–5 下把手唤醒它，然后扫描。连接后只需订阅 2AD1，不动任何设置。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    model.startScanning()
                } label: {
                    Label("扫描划船机", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    private var initializingCard: some View {
        SurfaceCard {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在准备蓝牙…").font(.headline)
            }
        }
    }

    private var permissionCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("蓝牙权限未开启", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text("本 App 需要蓝牙直接连划船机。请在系统设置里允许「小莫划船机」使用蓝牙。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("去系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                Button("允许了，重试") { model.startScanning() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var bluetoothOffCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("蓝牙已关闭", systemImage: "bluetooth.slash")
                    .font(.headline)
                Text("请在控制中心或系统设置中打开蓝牙，然后回来重试。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("重试") { model.startScanning() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var unsupportedCard: some View {
        SurfaceCard {
            Label("这台设备不支持低功耗蓝牙", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text("需要一台带低功耗蓝牙的 iPhone。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Session area

    @ViewBuilder private var sessionArea: some View {
        if let session = model.activeSession {
            liveMetricsCard(session)
            Button(role: .destructive) {
                showEndConfirmation = true
            } label: {
                Label("结束本轮", systemImage: "stop.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else {
            waitingCard
        }
    }

    private var waitingCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "figure.rower")
                        .font(.title2)
                        .foregroundStyle(.teal)
                    Text("等待第一桨").font(.headline)
                }
                Text("拉一下把手，收到第一帧带动桨频或功率的数据就会自动开始一轮，并按 1 Hz 存入本机。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if model.isWaitingForResetAfterEnd {
                    Text("上一轮已保存，设备计数还没复零。等它归零会自动开始下一轮；也可以直接新建。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("开始新会话") { model.startNewSession() }
                    .buttonStyle(.bordered)
                if model.latestSample == nil {
                    Text("提示：静止时的 2AD1 帧仍会 1 Hz 推送，但只有出现桨频 / 功率才会自动开轮。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func liveMetricsCard(_ session: RowingSession) -> some View {
        let sample = model.latestSample
        // Session totals are deltas from the attach baseline. Keep the largest
        // delta seen so zero frames after a device counter reset do not empty the UI.
        let duration = max(session.durationS, session.durationDelta(forCumulative: sample?.durationS ?? 0))
        let distance = max(session.distanceM, session.distanceDelta(forCumulative: sample?.distanceM ?? 0))
        let strokes = max(session.strokes, session.strokesDelta(forCumulative: sample?.strokes ?? 0))
        let kcal = max(session.kcal, session.kcalDelta(forCumulative: sample?.kcal ?? 0))
        let cadence = sample.map { RowerFormat.cadence($0.cadenceSpm) } ?? "—"
        let pace = sample.map { RowerFormat.pace($0.paceSecPer500m) } ?? "—"
        let power = sample.map { String($0.powerW) } ?? "—"
        let speed = sample.map { String(format: "%.2f", $0.speedMps) } ?? "—"

        return SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    StatusBadge(text: model.phaseLabel, color: phaseColor)
                    Spacer()
                    Text("本轮").font(.caption).foregroundStyle(.secondary)
                }

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("时长").font(.caption).foregroundStyle(.secondary)
                        Text(RowerFormat.clock(duration))
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text("设备计时 · 不含连接空闲")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("距离").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(distance)")
                                .font(.system(size: 40, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("m").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    }
                }

                Divider()

                LazyVGrid(columns: columns, spacing: 10) {
                    MetricTile(label: "桨频", value: cadence, unit: "spm", symbol: "speedometer")
                    MetricTile(label: "配速 /500m", value: pace, unit: "", symbol: "timer")
                    MetricTile(label: "功率", value: power, unit: "W", symbol: "bolt.fill")
                    MetricTile(label: "桨数", value: "\(strokes)", unit: "桨", symbol: "repeat")
                    MetricTile(label: "热量", value: "\(kcal)", unit: "kcal", symbol: "flame.fill", tint: .orange)
                    MetricTile(label: "速度", value: speed, unit: "m/s", symbol: "arrow.right")
                }

                Text("平均桨频 \(RowerFormat.number(session.avgCadenceSpm)) spm · 最高 \(RowerFormat.number(session.peakCadenceSpm)) spm · 平均功率 \(RowerFormat.number(session.avgPowerW)) W · 最高 \(session.peakPowerW) W")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var phaseColor: Color {
        let label = model.phaseLabel
        if label == "划行中" { return .teal }
        if label.contains("断开") { return .orange }
        if label == "休息中" { return .orange }
        return .secondary
    }

    // MARK: - Diagnostics and tips

    private var diagnosticsCard: some View {
        SurfaceCard {
            DisclosureGroup(isExpanded: $showDiagnostics) {
                VStack(alignment: .leading, spacing: 6) {
                    diagnosticRow("收到 2AD1 帧", "\(model.framesReceived)")
                    diagnosticRow("解码失败", "\(model.framesRejected)")
                    diagnosticRow("最大帧间隔", String(format: "%.1f s", model.maxFrameGap))
                    diagnosticRow("超过 2.5 s 的间隔", "\(model.gapsOver2_5s) 次")
                    diagnosticRow("本轮已存采样", "\(model.activeSession?.sampleCount ?? 0) 条")
                    Text("验收用：连续划 30 分钟，检查「解码失败」是否一直为 0、最大帧间隔是否接近 1 秒。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(.teal)
                    Text("数据诊断")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(model.framesReceived) 帧")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func diagnosticRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.footnote.monospacedDigit())
        }
    }

    private var tipsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("使用提示", systemImage: "lightbulb")
                .font(.subheadline.weight(.semibold))
            Text("· 静止约 20 秒会断链；拉一下把手就会唤醒，并自动接回本轮。\n· 休息时的零桨频帧照常记录，不会结束本轮。\n· 只读连接：不写控制点、不改阻力、不碰 DFU。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}
