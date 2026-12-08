import Photos
import SwiftUI

struct HistoryScreen: View {
    let api: WorkspaceAPI

    @EnvironmentObject private var model: AppModel
    @State private var items: [HistoryItem] = []
    @State private var hasMore = false
    @State private var loading = true
    @State private var failure: String?

    private var reportedJobs: [TryOnJob] {
        model.jobs.filter { $0.state != .succeeded }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !reportedJobs.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(reportedJobs) { JobStatusRow(job: $0) }
                    }
                }
                if loading && items.isEmpty {
                    ProgressView("加载历史…").padding(25)
                } else if let failure {
                    StudioMessage(title: "历史无法打开", icon: "clock.badge.exclamationmark", detail: failure)
                    Button("重新加载") { Task { await load() } }.buttonStyle(StudioButton(kind: .outline))
                } else if items.isEmpty {
                    StudioMessage(title: "还没有成片", icon: "clock", detail: "完成一次试穿后，成片和原图会保存到这里。")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 16) {
                        ForEach(items) { item in
                            NavigationLink {
                                HistoryDetailScreen(api: api, historyID: item.id)
                            } label: {
                                card(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if hasMore {
                        Button(loading ? "正在加载…" : "加载更多") {
                            Task { await load(more: true) }
                        }
                        .buttonStyle(StudioButton(kind: .outline))
                        .disabled(loading)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Studio.background.ignoresSafeArea())
        .navigationTitle("生成历史")
        .task { await load() }
        .refreshable {
            async let statuses: Void = model.refreshJobs()
            await load()
            await statuses
        }
        .onChange(of: model.result?.id) { _, next in
            if next != nil { Task { await load() } }
        }
    }

    private func card(_ item: HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PhotoThumbnail(asset: item.result, api: api, ratio: 0.79)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let date = item.date {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.subheadline.weight(.semibold))
                    } else {
                        Text("试穿成片").font(.subheadline.weight(.semibold))
                    }
                    Text(item.garmentCount == 0 ? "仅成片" : "\(item.garmentCount) 件商品")
                        .font(.caption)
                        .foregroundStyle(Studio.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Studio.muted)
            }
            .padding(.horizontal, 4)
        }
        .accessibilityElement(children: .combine)
    }

    private func load(more: Bool = false) async {
        if more && loading { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page = try await api.history(offset: more ? items.count : 0)
            if more {
                let seen = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !seen.contains($0.id) })
            } else {
                items = page.items
            }
            hasMore = page.hasMore
        } catch is CancellationError {} catch {
            if case WorkspaceError.server(401, _) = error { model.show(error) }
            else { failure = error.localizedDescription }
        }
    }
}

struct HistoryDetailScreen: View {
    let api: WorkspaceAPI
    let historyID: String
    var initial: HistoryDetail? = nil

    @EnvironmentObject private var model: AppModel
    @State private var detail: HistoryDetail?
    @State private var exportPhoto: LocalPhoto?
    @State private var failure: String?
    @State private var saved = false
    @State private var saving = false

    private var displayed: HistoryDetail? { detail ?? initial }

    var body: some View {
        ScrollView {
            if let current = displayed {
                VStack(alignment: .leading, spacing: 17) {
                    SectionHeading(title: "试穿成片")
                    PhotoThumbnail(asset: current.result, api: api, ratio: 0.78, contentMode: .fit)
                    exportActions(current.result)
                    SectionHeading(title: "任务原图")
                    if let person = current.model {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 10)], spacing: 12) {
                            source(person, label: "模特原图")
                            ForEach(Array(current.garments.enumerated()), id: \.offset) { index, asset in
                                source(asset, label: "商品原图 \(index + 1)")
                            }
                        }
                    } else {
                        Text("这笔旧任务只保存了成片。")
                            .font(.subheadline).foregroundStyle(Studio.muted)
                    }
                }
                .padding(18)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            } else if let failure {
                StudioMessage(title: "详情无法打开", icon: "exclamationmark.circle", detail: failure)
                Button("重新加载") { Task { await fetch() } }.padding()
            } else {
                ProgressView("加载成片…").padding(24)
            }
        }
        .background(Studio.background.ignoresSafeArea())
        .navigationTitle("试穿详情")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let current = displayed, current.model != nil, !current.garments.isEmpty {
                Button("用这套素材再生成") {
                    Task { await model.reuse(current) }
                }
                .buttonStyle(StudioButton())
                .disabled(model.busy)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
                .background(Studio.background)
            }
        }
        .task(id: historyID) { await fetch() }
        .alert("已保存到照片", isPresented: $saved) {
            Button("知道了", role: .cancel) {}
        }
    }

    private func exportActions(_ asset: Asset) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await savePhoto(asset) }
            } label: {
                Label(saving ? "正在保存" : "保存到相册", systemImage: "arrow.down.to.line")
            }
            .buttonStyle(StudioButton(kind: .outline))
            .disabled(saving)
            if let exportPhoto {
                ShareLink(item: exportPhoto.file) {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(StudioButton(kind: .outline))
            } else {
                Button {
                    Task { await prepareShare(asset) }
                } label: {
                    Label("准备分享", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(StudioButton(kind: .outline))
            }
        }
    }

    private func source(_ asset: Asset, label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            PhotoThumbnail(asset: asset, api: api)
            Text(label).font(.caption.weight(.medium)).foregroundStyle(Studio.muted)
        }
    }

    private func fetch() async {
        failure = nil
        do {
            let fresh = try await api.detail(historyID)
            detail = fresh
            exportPhoto = try? await api.photo(fresh.result)
        } catch is CancellationError {} catch {
            if case WorkspaceError.server(401, _) = error { model.show(error) }
            else { failure = error.localizedDescription }
        }
    }

    private func prepareShare(_ asset: Asset) async {
        do { exportPhoto = try await api.photo(asset) }
        catch { model.show(error) }
    }

    private func savePhoto(_ asset: Asset) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let photo: LocalPhoto
            if let exportPhoto { photo = exportPhoto }
            else { photo = try await api.photo(asset) }
            let allowed = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard allowed == .authorized || allowed == .limited else {
                throw WorkspaceError.server(0, "请在 iPhone 设置中允许试穿工作台添加照片。")
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: photo.file)
            }
            saved = true
        } catch { model.show(error) }
    }
}
