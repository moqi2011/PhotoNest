import Photos
import PhotoNestBackup
import SwiftUI

/// 技术验证页面（开发计划 M1b）：PhotoKit 导出与后台上传。正式界面在验证结论出来后再做。
struct SpikeView: View {
    @Bindable var model: SpikeModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                serverSection
                librarySection
                exportedSection
                uploadSection
                Section {
                    NavigationLink("诊断日志") { LogView(model: model) }
                }
            }
            .navigationTitle("PhotoNest 验证")
            .overlay(alignment: .bottom) { statusBar }
        }
        .task { await model.onAppear() }
        .task {
            // 上传进度由后台会话在任意时刻更新，界面定时刷新
            while !Task.isCancelled {
                await model.refreshUploads()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.note("进入后台")
            case .active: model.note("回到前台")
            default: break
            }
        }
    }

    private var serverSection: some View {
        Section {
            TextField("服务器地址", text: $model.address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            LabeledContent("状态", value: model.serverStatus)
            Button("检查连接") { Task { await model.checkServer() } }
            if model.loggedIn {
                Button("退出登录", role: .destructive) { Task { await model.logout() } }
            } else {
                TextField("用户名", text: $model.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码", text: $model.password)
                Button("登录") { Task { await model.login() } }
                    .disabled(model.username.trimmed.isEmpty || model.password.isEmpty)
            }
        } header: {
            Text("服务器")
        } footer: {
            Text(model.loggedIn ? "已登录" : "第一次连接局域网地址时，系统会询问是否允许访问本地网络，请选“允许”。")
        }
    }

    private var librarySection: some View {
        Section("相册") {
            LabeledContent("权限", value: model.authorization.text)
            if model.authorization == .notDetermined || model.authorization == .denied {
                Button("请求相册权限") { Task { await model.requestPhotos() } }
            }
            if let counts = model.counts {
                LabeledContent("照片", value: "\(counts.photos)（实况 \(counts.livePhotos)）")
                LabeledContent("视频", value: "\(counts.videos)")
                Stepper("导出最近 \(model.exportLimit) 项", value: $model.exportLimit, in: 1...200)
                Button("导出（照片与视频）") { Task { await model.export(videosOnly: false) } }
                Button("只导出视频") { Task { await model.export(videosOnly: true) } }
            }
        }
    }

    @ViewBuilder
    private var exportedSection: some View {
        if !model.exported.isEmpty {
            Section("已导出 \(model.exported.count) 项") {
                ForEach(model.exported) { asset in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(asset.title).font(.subheadline.bold())
                            Spacer()
                            Text(asset.type).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(asset.files) { file in
                            Text(
                                "\(file.role)：\(bytes(file.size))，\(String(format: "%.2f", file.seconds)) 秒"
                                    + (file.fromICloud ? "，iCloud" : "")
                            )
                            .font(.caption)
                            Text(file.sha256.prefix(16) + "…").font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                        Text("资源：" + asset.resourceTypes.joined(separator: ", "))
                            .font(.caption2).foregroundStyle(.secondary)
                        if let error = asset.error {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }
                    }
                }
            }
        }
    }

    private var uploadSection: some View {
        Section {
            Button("上传已导出的项目") { Task { await model.uploadAll() } }
                .disabled(!model.loggedIn || model.exported.isEmpty)
            LabeledContent("系统中排队的分片", value: "\(model.pendingTasks)")
            ForEach(model.uploads, id: \.id) { upload in
                let progress = upload.progress
                VStack(alignment: .leading, spacing: 2) {
                    Text(upload.label).font(.subheadline)
                    if upload.assetID != nil {
                        Text("已完成").font(.caption).foregroundStyle(.green)
                    } else {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                        Text("\(progress.done)/\(progress.total) 个分片").font(.caption)
                    }
                }
            }
            if !model.uploads.isEmpty || !model.exported.isEmpty {
                Button("清空上传记录与导出文件", role: .destructive) { Task { await model.reset() } }
            }
        } header: {
            Text("后台上传")
        } footer: {
            Text("开始上传后可以切到后台、锁屏，或在多任务中划掉 App，再回来看进度和日志。")
        }
    }

    @ViewBuilder
    private var statusBar: some View {
        if let busy = model.busy {
            Label("\(busy)…", systemImage: "hourglass")
                .padding(10)
                .background(.regularMaterial, in: Capsule())
                .padding()
        } else if let error = model.lastError {
            Text(error)
                .font(.footnote)
                .padding(10)
                .background(.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .padding()
                .onTapGesture { model.lastError = nil }
        }
    }
}

struct LogView: View {
    let model: SpikeModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(model.logText.isEmpty ? "（没有日志）" : model.logText)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                Color.clear.frame(height: 1).id("end")
            }
            .onChange(of: model.logText) { proxy.scrollTo("end") }
        }
        .navigationTitle("诊断日志")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("刷新") { Task { await model.loadLog() } }
                ShareLink(item: model.services.log.fileURL)
                Button("清空", role: .destructive) { Task { await model.clearLog() } }
            }
        }
        .task { await model.loadLog() }
    }
}

private func bytes(_ count: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}
