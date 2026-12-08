import Photos
import SwiftUI

struct HistoryScreen: View {
    let api: WorkspaceAPI

    @EnvironmentObject private var model: AppModel
    @State private var items: [TryOnRecord] = []
    @State private var hasMore = false
    @State private var loading = true
    @State private var failure: String?
    @State private var term = ""
    @State private var state: TryOnJob.State?
    @State private var day: Date?
    @State private var dateInput = Date()
    @State private var showingDate = false
    @State private var activeLoad = UUID()
    @State private var nextOffset = 0

    private struct Criteria: Equatable {
        let term: String
        let state: TryOnJob.State?
        let day: Date?
    }

    private var criteria: Criteria { Criteria(term: term, state: state, day: day) }
    private var jobStates: [String] { model.jobs.map { $0.id + ":" + $0.state.rawValue } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                searchField
                filters
                if let failure {
                    StudioMessage(title: "历史无法打开", icon: "clock.badge.exclamationmark", detail: failure)
                    Button("重新加载") { Task { await load() } }.buttonStyle(StudioButton(kind: .outline))
                } else if loading && items.isEmpty {
                    ProgressView("加载历史…").padding(25)
                } else if items.isEmpty {
                    StudioMessage(title: "没有符合条件的记录", icon: "clock",
                                  detail: "生成任务和成片会出现在这里。")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(items) { item in
                            NavigationLink {
                                HistoryDetailScreen(api: api, historyID: item.id) {
                                    Task { await load() }
                                }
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
        .task(id: criteria) {
            if !term.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
            }
            await load()
        }
        .refreshable {
            await model.refreshJobs(reportErrors: false)
            await load()
        }
        .onChange(of: jobStates) { _, _ in Task { await load() } }
        .sheet(isPresented: $showingDate) {
            NavigationStack {
                Form {
                    DatePicker("生成日期", selection: $dateInput, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                }
                .navigationTitle("按日期筛选")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showingDate = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("应用") {
                            day = Calendar.current.startOfDay(for: dateInput)
                            showingDate = false
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
            TextField("搜索名称、备注或任务编号", text: $term)
                .submitLabel(.search)
                .accessibilityLabel("搜索历史任务")
            if !term.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") { term = "" }
                    .labelStyle(.iconOnly)
            }
        }
        .padding(12)
        .background(Studio.wash, in: RoundedRectangle(cornerRadius: 10))
    }

    private var filters: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("任务状态", selection: $state) {
                    Text("全部状态").tag(nil as TryOnJob.State?)
                    ForEach(TryOnJob.State.allCases) { status in
                        Text(status.label).tag(Optional(status))
                    }
                }
            } label: {
                Label(state?.label ?? "全部状态", systemImage: "line.3.horizontal.decrease")
            }
            Menu {
                Button("选择日期") {
                    dateInput = day ?? Date()
                    showingDate = true
                }
                Button("不限日期") { day = nil }
            } label: {
                Label(day?.formatted(date: .abbreviated, time: .omitted) ?? "不限日期", systemImage: "calendar")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Studio.accent)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Studio.paper, in: RoundedRectangle(cornerRadius: 10))
    }

    private func card(_ item: TryOnRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let result = item.result {
                PhotoThumbnail(asset: result, api: api, ratio: 0.79, contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: Studio.radius)
                    .fill(Studio.wash)
                    .aspectRatio(0.79, contentMode: .fit)
                    .overlay {
                        Label(item.state.label, systemImage: item.state.isActive ? "clock" : "exclamationmark.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Studio.accent)
                            .padding(8)
                    }
            }
            Text(item.displayName).font(.subheadline.weight(.semibold)).lineLimit(2)
            if let date = item.date {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Studio.muted)
            }
            Text(item.garmentCount == 0 ? "仅成片" : "\(item.garmentCount) 件商品")
                .font(.caption2).foregroundStyle(Studio.muted)
            if !item.note.isEmpty {
                Text(item.note).font(.caption2).foregroundStyle(Studio.muted).lineLimit(2)
            }
        }
        .padding(8)
        .background(Studio.paper, in: RoundedRectangle(cornerRadius: Studio.radius))
        .accessibilityElement(children: .combine)
    }

    private func load(more: Bool = false) async {
        if more && loading { return }
        let request = UUID()
        let search = criteria
        activeLoad = request
        loading = true
        failure = nil
        defer { if activeLoad == request { loading = false } }
        let offset = more ? nextOffset : 0
        let interval = search.day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
        do {
            let page = try await api.records(offset: offset, state: search.state, term: search.term, day: interval)
            guard activeLoad == request, !Task.isCancelled, criteria == search else { return }
            if more {
                let seen = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !seen.contains($0.id) })
            } else {
                items = page.items
            }
            nextOffset = offset + page.items.count
            hasMore = page.hasMore
        } catch {
            guard activeLoad == request, !Task.isCancelled, criteria == search else { return }
            if case WorkspaceError.server(401, _) = error { model.show(error) }
            else { failure = error.localizedDescription }
        }
    }
}

struct HistoryDetailScreen: View {
    let api: WorkspaceAPI
    let historyID: String
    var onChange: () -> Void = {}

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var detail: TryOnRecord?
    @State private var exportPhoto: LocalPhoto?
    @State private var failure: String?
    @State private var saved = false
    @State private var saving = false
    @State private var confirmingReuse = false
    @State private var showingLabel = false

    var body: some View {
        ScrollView {
            if let record = detail {
                VStack(alignment: .leading, spacing: 17) {
                    taskInformation(record)
                    if let result = record.result {
                        SectionHeading(title: "试穿成片")
                        PhotoThumbnail(asset: result, api: api, ratio: 0.78, contentMode: .fit)
                        exportActions(result)
                    }
                    SectionHeading(title: "任务原图")
                    if let person = record.model {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 10)], spacing: 12) {
                            source(person, label: "模特原图")
                            ForEach(Array((record.garments ?? []).enumerated()), id: \.offset) { index, asset in
                                source(asset, label: "商品原图 \(index + 1)")
                            }
                        }
                    } else {
                        Text("这笔任务未保留原图。").font(.subheadline).foregroundStyle(Studio.muted)
                    }
                }
                .padding(18)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            } else if let failure {
                StudioMessage(title: "详情无法打开", icon: "exclamationmark.circle", detail: failure)
                Button("重新加载") { Task { await fetch() } }.padding()
            } else {
                ProgressView("加载任务…").padding(24)
            }
        }
        .background(Studio.background.ignoresSafeArea())
        .navigationTitle("试穿详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if detail != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑备注", systemImage: "pencil") { showingLabel = true }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let record = detail, let person = record.model, let garments = record.garments, !garments.isEmpty {
                Button("带回试穿") {
                    if model.modelPhoto != nil || !model.garments.isEmpty { confirmingReuse = true }
                    else { Task { await bringBack(person, garments) } }
                }
                .buttonStyle(StudioButton())
                .disabled(model.busy)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
                .background(Studio.background)
                .alert("替换当前试穿素材？", isPresented: $confirmingReuse) {
                    Button("取消", role: .cancel) {}
                    Button("带回试穿") { Task { await bringBack(person, garments) } }
                } message: {
                    Text("将切换为这笔记录的模特照和商品图。")
                }
            }
        }
        .task(id: historyID) { await fetch() }
        .refreshable { await fetch() }
        .onChange(of: model.jobs.first(where: { $0.id == historyID })?.state) { _, _ in
            Task { await fetch() }
        }
        .sheet(isPresented: $showingLabel) {
            if let record = detail {
                RecordLabelEditor(api: api, record: record) { updated in
                    detail = updated
                    onChange()
                }
            }
        }
        .alert("已保存到照片", isPresented: $saved) {
            Button("知道了", role: .cancel) {}
        }
    }

    private func taskInformation(_ record: TryOnRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: record.displayName)
            Label(record.state.label, systemImage: record.state == .succeeded ? "checkmark.circle" : "clock")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Studio.accent)
            if let date = record.date {
                Text(date.formatted(date: .abbreviated, time: .shortened))
            }
            Text("\(record.provider == "media-mcp" ? "万相" : record.provider) · \(record.garmentCount) 件商品")
            Text("任务编号 \(record.id)").font(.caption.monospaced()).textSelection(.enabled)
            if let message = record.message { Text(message).textSelection(.enabled) }
            if !record.note.isEmpty {
                Text(record.note).foregroundStyle(Studio.ink).textSelection(.enabled)
            }
        }
        .font(.footnote)
        .foregroundStyle(Studio.muted)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Studio.paper, in: RoundedRectangle(cornerRadius: Studio.radius))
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
            PhotoThumbnail(asset: asset, api: api, contentMode: .fit)
            Text(label).font(.caption.weight(.medium)).foregroundStyle(Studio.muted)
        }
    }

    private func fetch() async {
        failure = nil
        do {
            let fresh = try await api.record(historyID)
            guard !Task.isCancelled else { return }
            if detail?.result != fresh.result { exportPhoto = nil }
            detail = fresh
            if exportPhoto == nil, let result = fresh.result { exportPhoto = try? await api.photo(result) }
        } catch is CancellationError {} catch {
            if case WorkspaceError.server(401, _) = error { model.show(error) }
            else { failure = error.localizedDescription }
        }
    }

    private func bringBack(_ person: Asset, _ garments: [Asset]) async {
        if await model.reuse(model: person, garments: garments) { dismiss() }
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

private struct RecordLabelEditor: View {
    let api: WorkspaceAPI
    let record: TryOnRecord
    let onSave: (TryOnRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var note = ""
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("任务名称", text: $title)
                TextField("备注", text: $note, axis: .vertical).lineLimit(3...8)
                if let failure { Text(failure).foregroundStyle(Studio.accent) }
            }
            .navigationTitle("编辑任务名称和备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(saving || title.count > 100 || note.count > 1000)
                }
            }
            .onAppear {
                title = record.title
                note = record.note
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await api.labelRecord(record.id, title: title, note: note)
            onSave(updated)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
