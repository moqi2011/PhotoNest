import PhotoNestBackup
import SwiftUI

/// 备份页（B-3）：总进度、当前在做什么、正在上传的项目、失败列表入口
struct BackupView: View {
    let model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !model.isAuthorized {
                        PermissionCard(model: model)
                    } else if model.authorization == .limited {
                        NoticeCard(
                            systemImage: "photo.badge.exclamationmark", tint: .orange,
                            text: "只授权了部分照片，其余照片不会备份。可在系统设置中改为“所有照片”。",
                            action: ("去设置", openSettings))
                    }
                    if !model.serverReachable {
                        NoticeCard(
                            systemImage: "wifi.exclamationmark", tint: .red,
                            text: "连接不上服务器，回到能连上的网络后会自动继续。", action: nil)
                    }
                    ProgressCard(model: model)
                    StatsRow(model: model)
                    if !model.uploads.isEmpty {
                        UploadsCard(uploads: model.uploads)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("备份")
            .refreshable { await model.becameActive() }
        }
        .task {
            // 进度由引擎与后台会话在任意时刻更新，界面每秒读一次
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// 圆环进度 + 状态文字 + 开始/停止
private struct ProgressCard: View {
    let model: AppModel

    var body: some View {
        let summary = model.summary
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.accentColor.opacity(0.15), lineWidth: 14)
                Circle()
                    .trim(from: 0, to: summary.fraction)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut, value: summary.fraction)
                VStack(spacing: 4) {
                    if summary.total > 0, summary.remaining == 0 {
                        Image(systemName: "checkmark")
                            .font(.system(size: 40, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text(summary.fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    Text("\(summary.done + summary.skipped) / \(summary.total)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .frame(width: 170, height: 170)
            .padding(.top, 8)

            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    if model.engine.isRunning { ProgressView().controlSize(.small) }
                    Text(model.phaseText)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let error = model.engine.lastError {
                    Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                } else if let finished = model.engine.finishedAt, !model.engine.isRunning {
                    Text("上次检查：\(finished.formatted(.relative(presentation: .named)))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if model.engine.isRunning {
                Button("停止", role: .destructive) { model.stopBackup() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            } else {
                Button {
                    model.startBackup()
                } label: {
                    Label("立即备份", systemImage: "arrow.up.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.isAuthorized)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// 已备份 / 待备份 / 失败
private struct StatsRow: View {
    let model: AppModel

    var body: some View {
        let summary = model.summary
        HStack(spacing: 12) {
            StatTile(title: "已备份", value: summary.done + summary.skipped, systemImage: "checkmark.circle.fill", tint: .green)
            StatTile(title: "待备份", value: summary.pending + summary.inFlight, systemImage: "clock.fill", tint: .blue)
            NavigationLink {
                FailedListView(model: model)
            } label: {
                StatTile(
                    title: "失败", value: summary.failed, systemImage: "exclamationmark.triangle.fill",
                    tint: summary.failed > 0 ? .orange : .secondary, showsChevron: true)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: Int
    let systemImage: String
    let tint: Color
    var showsChevron = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: systemImage).foregroundStyle(tint)
                Spacer()
                if showsChevron {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
            }
            Text(value, format: .number)
                .font(.title2.bold())
                .monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// 正在上传的项目及其分片进度
private struct UploadsCard: View {
    let uploads: [PendingUpload]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("正在上传").font(.headline)
            ForEach(uploads.prefix(5), id: \.id) { upload in
                let progress = upload.progress
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(upload.label).font(.subheadline).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let bytes = upload.bytes {
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                }
            }
            if uploads.count > 5 {
                Text("还有 \(uploads.count - 5) 项").font(.caption).foregroundStyle(.secondary)
            }
            Text("切到后台或锁屏后，系统会继续上传。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// 还没有相册权限
private struct PermissionCard: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
            Text("需要访问相册").font(.headline)
            Text("PhotoNest 读取相册里的原始照片和视频，备份到你的服务器，不会修改或删除手机上的照片。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if model.authorization == .notDetermined {
                Button("允许访问相册") { Task { await model.requestAuthorization() } }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("去系统设置中允许") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct NoticeCard: View {
    let systemImage: String
    let tint: Color
    let text: String
    let action: (String, () -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.subheadline)
                if let action {
                    Button(action.0, action: action.1).font(.subheadline.bold())
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// 失败列表（B-12）：原因与重试
struct FailedListView: View {
    let model: AppModel

    var body: some View {
        List {
            if model.failed.isEmpty {
                ContentUnavailableView("没有失败的项目", systemImage: "checkmark.circle", description: Text("所有照片都已备份或正在备份。"))
            } else {
                Section {
                    ForEach(model.failed, id: \.localIdentifier) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: item.mediaType == "video" ? "video" : "photo")
                                    .foregroundStyle(.secondary)
                                Text(item.title ?? "未命名").font(.subheadline).lineLimit(1)
                                Spacer()
                                if let created = item.createdAt {
                                    Text(created, format: .dateTime.year().month().day())
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(item.lastError ?? "未知原因").font(.caption).foregroundStyle(.red)
                            if let retry = item.retryAt {
                                Text("将于 \(retry.formatted(.relative(presentation: .named)))自动重试（第 \(item.failures) 次失败）")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("已失败 \(item.failures) 次，不再自动重试").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("失败的项目会按间隔自动重试，也可以立即重试全部。")
                }
            }
        }
        .navigationTitle("失败")
        .toolbar {
            if !model.failed.isEmpty {
                Button("全部重试") { model.retryFailed() }
            }
        }
    }
}
