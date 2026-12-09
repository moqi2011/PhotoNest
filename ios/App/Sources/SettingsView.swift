import PhotoNestCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var confirmLogout = false
    @State private var confirmReset = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（\(build)）"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    LabeledContent("当前地址") {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(model.serverReachable ? Color.green : Color.red)
                                .frame(width: 8, height: 8)
                            Text(model.activeAddress ?? "未连接").lineLimit(1).truncationMode(.middle)
                        }
                    }
                    let addresses = ConnectionStore.addresses
                    if !addresses.lan.isEmpty { LabeledContent("内网", value: addresses.lan) }
                    if !addresses.wan.isEmpty { LabeledContent("外网", value: addresses.wan) }
                    LabeledContent("账号", value: model.username)
                    Button("重新检测连接") { Task { await model.becameActive() } }
                    Button("退出登录", role: .destructive) { confirmLogout = true }
                }

                Section {
                    Toggle("打开 App 时自动备份", isOn: $model.settings.autoBackup)
                    Toggle("仅在 Wi-Fi 下备份", isOn: $model.settings.wifiOnly)
                    Toggle("仅在充电时备份", isOn: $model.settings.chargingOnly)
                    Toggle("低电量模式时暂停", isOn: $model.settings.pauseOnLowPower)
                    Toggle("备份时屏幕常亮", isOn: $model.settings.keepScreenOn)
                } header: {
                    Text("备份")
                } footer: {
                    Text("首次备份照片较多时，建议打开“屏幕常亮”并接上电源。")
                }

                Section("相册") {
                    LabeledContent("访问权限", value: model.authorization.text)
                    Button("在系统设置中修改") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }

                Section {
                    NavigationLink("诊断日志") { LogView(log: model.services.log) }
                    Button("重新核对全部照片") { confirmReset = true }
                } header: {
                    Text("诊断")
                } footer: {
                    Text("“重新核对”会清空本机的备份记录，再与服务器逐一核对；已备份的照片不会重复上传。")
                }

                Section {
                    LabeledContent("版本", value: version)
                }
            }
            .navigationTitle("设置")
            .confirmationDialog("退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { Task { await model.logout() } }
            } message: {
                Text("正在进行的上传会被取消。服务器上已备份的照片不受影响。")
            }
            .confirmationDialog("重新核对全部照片？", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("重新核对", role: .destructive) {
                    Task {
                        await model.resetLocalRecords()
                        model.startBackup()
                    }
                }
            }
        }
    }
}

/// 诊断日志：查看、分享、清空
struct LogView: View {
    let log: EventLog
    @State private var text = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "（没有日志）" : text)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Color.clear.frame(height: 1).id("end")
            }
            .onChange(of: text) { proxy.scrollTo("end") }
        }
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: log.fileURL)
                Menu {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { text = await log.contents() } }
                    Button("清空", systemImage: "trash", role: .destructive) {
                        Task {
                            await log.clear()
                            text = ""
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task { text = await log.contents() }
    }
}
