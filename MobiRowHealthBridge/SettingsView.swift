import SwiftUI

struct SettingsView: View {
    @AppStorage(AppSettings.phoneHealthExportKey) private var phoneHealthExportEnabled = false

    var body: some View {
        Form {
            Section {
                Toggle("没有手表时，由手机写入「健康」", isOn: $phoneHealthExportEnabled)
            } header: {
                Text("Apple 健康")
            } footer: {
                Text("默认关闭：有 Apple Watch 时，训练由手表写。打开后，结束本机会话时由手机用 Gate 3 的 HealthKitWriter 写一条；首次仍需在历史详情里授权。")
            }

            Section("数据") {
                Text("1 Hz 采样与历史只保存在本机；健康 App 只收训练摘要（时长、距离、能量）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设置")
    }
}
