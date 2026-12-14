import SwiftUI
import Charts
import MobiRowerCore

struct HistoryView: View {
    @EnvironmentObject private var model: RowerModel
    @State private var pendingDeletion: RowingSession?

    var body: some View {
        Group {
            if model.sessions.isEmpty {
                ContentUnavailableView(
                    "还没有划船记录",
                    systemImage: "figure.rower",
                    description: Text("连接划船机，拉一下把手开始第一轮。记录只保存在这台手机里。")
                )
            } else {
                sessionList
            }
        }
        .navigationTitle("划船历史")
        .onAppear { model.refreshSessions() }
        .confirmationDialog(
            "删除这条划船记录？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let target = pendingDeletion { model.deleteSession(id: target.id) }
                pendingDeletion = nil
            }
            Button("取消", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text("这一轮的 \(pendingDeletion?.sampleCount ?? 0) 条采样也会一并删除，无法恢复。")
        }
    }

    private var sessionList: some View {
        List {
            Section {
                ForEach(model.sessions) { session in
                    NavigationLink(value: session.id) {
                        SessionRow(session: session)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !session.isActive {
                            Button(role: .destructive) {
                                pendingDeletion = session
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            } footer: {
                Text("共 \(model.sessions.count) 轮 · 数据只存在本机")
                    .font(.footnote)
            }
        }
        .listStyle(.insetGrouped)
        .navigationDestination(for: UUID.self) { id in
            HistoryDetailView(sessionID: id)
        }
    }
}

struct SessionRow: View {
    let session: RowingSession

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(RowerFormat.dateTime(session.startedAt))
                    .font(.body.weight(.semibold))
                Spacer(minLength: 6)
                if session.isActive {
                    Text("进行中")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.teal)
                }
            }
            HStack(spacing: 12) {
                Label(RowerFormat.clock(session.durationS), systemImage: "clock")
                Label("\(session.distanceM) m", systemImage: "ruler")
                Label("\(session.strokes) 桨", systemImage: "repeat")
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct HistoryDetailView: View {
    @EnvironmentObject private var model: RowerModel
    let sessionID: UUID

    @State private var session: RowingSession?
    @State private var samples: [StoredRowingSample] = []
    @State private var exportURL: URL?
    @State private var healthExportedAt: Date?
    @AppStorage(AppSettings.phoneHealthExportKey) private var phoneHealthExportEnabled = false
    @State private var healthBusy = false
    @State private var didLoad = false

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let session {
                    summaryCard(session)
                    if samples.count >= 2 { chartCard }
                    exportCard(session)
                    healthCard(session)
                    detailsCard(session)
                    Text("设备给出的功率与热量为估算值，不是标定功率计读数。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                } else if didLoad {
                    ContentUnavailableView("找不到这条记录", systemImage: "questionmark.circle")
                } else {
                    ProgressView().padding(.top, 80)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("本轮记录")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sessionID) { load() }
        .refreshable { load() }
    }

    private func load() {
        session = model.fetchSession(id: sessionID)
        samples = model.samples(for: sessionID)
        if let session { exportURL = model.makeCSVFile(for: session) } else { exportURL = nil }
        healthExportedAt = model.healthExportDate(for: sessionID)
        didLoad = true
    }

    private func summaryCard(_ session: RowingSession) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(RowerFormat.dateTime(session.startedAt))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    StatusBadge(text: session.isActive ? "进行中" : "已完成",
                                color: session.isActive ? .teal : .secondary)
                }
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("时长").font(.caption).foregroundStyle(.secondary)
                        Text(RowerFormat.clock(session.durationS))
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("距离").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(session.distanceM)")
                                .font(.system(size: 40, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            Text("m").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                LazyVGrid(columns: columns, spacing: 10) {
                    MetricTile(label: "桨数", value: "\(session.strokes)", unit: "桨", symbol: "repeat")
                    MetricTile(label: "热量", value: "\(session.kcal)", unit: "kcal", symbol: "flame.fill", tint: .orange)
                    MetricTile(label: "采样", value: "\(session.sampleCount)", unit: "条", symbol: "waveform.path.ecg")
                    MetricTile(label: "平均桨频", value: RowerFormat.number(session.avgCadenceSpm), unit: "spm", symbol: "speedometer")
                    MetricTile(label: "最高桨频", value: RowerFormat.number(session.peakCadenceSpm), unit: "spm", symbol: "arrow.up.right")
                    MetricTile(label: "最高功率", value: "\(session.peakPowerW)", unit: "W", symbol: "bolt.fill")
                }
                Text("平均桨频 / 平均功率是全部 1 Hz 采样（含静止帧）的算术平均：\(RowerFormat.number(session.avgCadenceSpm)) spm / \(RowerFormat.number(session.avgPowerW)) W。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var chartCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("桨频（spm）")
                    .font(.subheadline.weight(.semibold))
                CadenceChart(samples: samples)
                Divider().padding(.vertical, 2)
                Text("功率（W）")
                    .font(.subheadline.weight(.semibold))
                PowerChart(samples: samples)
                Text("横轴：本轮已过秒数（1 Hz 采样，含静止）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func exportCard(_ session: RowingSession) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("导出 CSV", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Text("CSV 暂时不可用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("\(samples.count) 条采样 · 文件名 \(RowingCSV.fileName(for: session)) · 字段与单位写在表头")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func healthCard(_ session: RowingSession) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 10) {
                if let healthExportedAt {
                    Label("已写入「健康」", systemImage: "heart.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.pink)
                    Text(RowerFormat.dateTime(healthExportedAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if session.isActive {
                    Text("结束这一轮后可以写入「健康」。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if !phoneHealthExportEnabled {
                    Text("手机写「健康」已关闭（默认）。有 Apple Watch 时由手表写。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("需要由手机写时，请在「设置」打开「没有手表时，由手机写入健康」。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button {
                        healthBusy = true
                        Task {
                            await model.exportToHealth(sessionID: session.id, askPermission: true)
                            healthExportedAt = model.healthExportDate(for: session.id)
                            healthBusy = false
                        }
                    } label: {
                        if healthBusy {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Label("写入「健康」", systemImage: "heart")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(healthBusy)
                }
                Text("只写训练摘要（划船类型、时长、距离、能量）；1 Hz 曲线仍留在本机与 CSV。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func detailsCard(_ session: RowingSession) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 7) {
                detailRow("开始", RowerFormat.dateTime(session.startedAt))
                if let endedAt = session.endedAt {
                    detailRow("结束", RowerFormat.dateTime(endedAt))
                }
                detailRow("器械", session.deviceName)
                detailRow("数据源", "FTMS 2AD1 · 1 Hz")
                detailRow("存储", "本机 SQLite · 不上传")
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).font(.footnote).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(value).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct CadenceChart: View {
    let samples: [StoredRowingSample]

    private var yMax: Double {
        max(1, (samples.map { $0.sample.cadenceSpm }.max() ?? 1) * 1.15)
    }

    var body: some View {
        Chart(samples) { item in
            AreaMark(
                x: .value("秒", item.elapsedS),
                y: .value("桨频", item.sample.cadenceSpm)
            )
            .foregroundStyle(.teal.opacity(0.14))
            .interpolationMethod(.catmullRom)
            LineMark(
                x: .value("秒", item.elapsedS),
                y: .value("桨频", item.sample.cadenceSpm)
            )
            .foregroundStyle(.teal)
            .lineStyle(StrokeStyle(lineWidth: 1.6))
            .interpolationMethod(.catmullRom)
        }
        .chartYScale(domain: 0...yMax)
        .frame(height: 120)
    }
}

private struct PowerChart: View {
    let samples: [StoredRowingSample]

    private var yMax: Double {
        max(1, (samples.map { Double($0.sample.powerW) }.max() ?? 1) * 1.15)
    }

    var body: some View {
        Chart(samples) { item in
            LineMark(
                x: .value("秒", item.elapsedS),
                y: .value("功率", Double(item.sample.powerW))
            )
            .foregroundStyle(.orange)
            .lineStyle(StrokeStyle(lineWidth: 1.6))
            .interpolationMethod(.catmullRom)
        }
        .chartYScale(domain: 0...yMax)
        .frame(height: 120)
    }
}