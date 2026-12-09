import Observation
import PhotoNestAPI
import PhotoNestBackup
import SwiftUI

/// 云端时间线（只读网格，用来确认备份结果）：按月分组，滚到底加载下一页
@MainActor
@Observable
final class CloudModel {
    struct Month: Identifiable {
        var id: String
        var title: String
        var assets: [Components.Schemas.AssetListItem]
    }

    var assets: [Components.Schemas.AssetListItem] = []
    var months: [Month] = []
    var serverURL: URL?
    var loading = false
    var error: String?
    private var cursor: String?
    private var finished = false

    func reload(_ services: AppServices) async {
        cursor = nil
        finished = false
        assets = []
        await loadMore(services)
    }

    func loadMore(_ services: AppServices) async {
        guard !loading, !finished else { return }
        guard let connection = await services.connections.current() else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await connection.assets(cursor: cursor)
            serverURL = connection.serverURL
            assets += page.results
            cursor = page.nextCursor
            finished = page.nextCursor == nil
            error = nil
            months = Self.group(assets)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// 签名地址是相对路径（/m/d/...），拼上当前服务器
    func url(_ path: String?) -> URL? {
        guard let path, let serverURL else { return nil }
        return URL(string: path, relativeTo: serverURL)?.absoluteURL
    }

    private static func group(_ assets: [Components.Schemas.AssetListItem]) -> [Month] {
        var months: [Month] = []
        for asset in assets {
            // local_date：拍摄地当地日期 YYYY-MM-DD
            let key = String(asset.localDate.prefix(7))
            if months.last?.id == key {
                months[months.count - 1].assets.append(asset)
            } else {
                let parts = key.split(separator: "-")
                let title = parts.count == 2 ? "\(parts[0]) 年 \(Int(parts[1]) ?? 0) 月" : key
                months.append(Month(id: key, title: title, assets: [asset]))
            }
        }
        return months
    }
}

struct CloudView: View {
    let model: AppModel
    @State private var cloud = CloudModel()
    @State private var viewing: Components.Schemas.AssetListItem?

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 2)]

    var body: some View {
        NavigationStack {
            Group {
                if cloud.assets.isEmpty {
                    if cloud.loading {
                        ProgressView()
                    } else if let error = cloud.error {
                        ContentUnavailableView {
                            Label("读取失败", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("重试") { Task { await cloud.reload(model.services) } }
                        }
                    } else {
                        ContentUnavailableView("还没有照片", systemImage: "photo.on.rectangle", description: Text("备份完成的照片会出现在这里。"))
                    }
                } else {
                    grid
                }
            }
            .navigationTitle("云端")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await cloud.reload(model.services) }
        }
        .task { if cloud.assets.isEmpty { await cloud.reload(model.services) } }
        .fullScreenCover(item: $viewing) { asset in
            AssetViewer(cloud: cloud, start: asset)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(cloud.months) { month in
                    Section {
                        ForEach(month.assets, id: \.id) { asset in
                            Thumbnail(asset: asset, url: cloud.url(asset.urls.value1.thumb))
                                .onTapGesture { viewing = asset }
                                .onAppear {
                                    if asset.id == cloud.assets.last?.id { Task { await cloud.loadMore(model.services) } }
                                }
                        }
                    } header: {
                        HStack {
                            Text(month.title).font(.headline)
                            Spacer()
                            Text("\(month.assets.count) 项").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.bar)
                    }
                }
            }
            if cloud.loading { ProgressView().padding() }
        }
    }
}

extension Components.Schemas.AssetListItem: @retroactive Identifiable {}

/// 网格中的一格：正方形缩略图，视频显示时长，Live Photo 显示标记
private struct Thumbnail: View {
    let asset: Components.Schemas.AssetListItem
    let url: URL?

    var body: some View {
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else if phase.error != nil {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else if url == nil {
                        // 服务端还在生成缩略图
                        Image(systemName: "hourglass").foregroundStyle(.secondary)
                    }
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) { badge }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var badge: some View {
        if asset._type.value1 == .video {
            Text(Duration.milliseconds(asset.durationMs ?? 0).formatted(.time(pattern: .minuteSecond)))
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(4)
        } else if asset._type.value1 == .livePhoto {
            Image(systemName: "livephoto")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(4)
        }
    }
}

/// 大图：左右滑动翻页，显示预览图（2048px）
private struct AssetViewer: View {
    let cloud: CloudModel
    @State var selection: String
    @Environment(\.dismiss) private var dismiss

    init(cloud: CloudModel, start: Components.Schemas.AssetListItem) {
        self.cloud = cloud
        _selection = State(initialValue: start.id)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(cloud.assets, id: \.id) { asset in
                    AsyncImage(url: cloud.url(asset.urls.value1.preview ?? asset.urls.value1.thumb)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else if phase.error != nil {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .tag(asset.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(.black)
            .ignoresSafeArea(edges: .bottom)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    if let asset = cloud.assets.first(where: { $0.id == selection }) {
                        VStack(spacing: 0) {
                            Text(asset.takenAt, format: .dateTime.year().month().day())
                                .font(.subheadline.bold())
                            Text(asset.takenAt, format: .dateTime.hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
