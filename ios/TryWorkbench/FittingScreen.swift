import PhotosUI
import SwiftUI

struct FittingScreen: View {
    let api: WorkspaceAPI
    let openSettings: () -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var personSelection: PhotosPickerItem?
    @State private var garmentSelection: [PhotosPickerItem] = []
    @State private var showPresets = false
    @State private var personImportError: String?
    @State private var allowGeneration = false
    @State private var confirmSeparate = false
    @State private var importing = false
    @State private var productPhoto: LocalPhoto?
    @State private var productBatch: ProductBatch?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                personSection
                garmentsSection
                if let job = model.currentJob, job.state != .succeeded {
                    JobStatusRow(job: job)
                    if job.state == .uncertain {
                        Button("开始一笔新的试穿") { confirmSeparate = true }
                            .buttonStyle(StudioButton(kind: .outline))
                    }
                }
                if model.uncertainUpload {
                    Text("上次上传尚未确认。可以先查看历史，重新提交时会沿用同一个任务编号。")
                        .font(.footnote)
                        .foregroundStyle(Studio.muted)
                }
                if let result = model.result {
                    NavigationLink {
                        HistoryDetailScreen(api: api, historyID: result.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                SectionHeading(title: "试穿成片")
                                Spacer()
                                Label("查看", systemImage: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Studio.accent)
                            }
                            PhotoThumbnail(asset: result.result, api: api, ratio: 0.83, contentMode: .fit)
                        }
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(Studio.background.ignoresSafeArea())
        .navigationTitle("试穿工作台")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .accessibilityLabel("工作台设置")
                    .disabled(model.busy)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(model.uncertainUpload ? "用同一任务编号重试" : "生成全身试穿图") {
                allowGeneration = true
            }
            .buttonStyle(StudioButton())
            .disabled(model.generationBlocked || importing)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(Studio.background)
        }
        .onChange(of: personSelection) { _, next in
            guard let next else { return }
            let session = model.sessionID
            let fromPresets = showPresets
            importing = true
            personImportError = nil
            Task {
                defer { importing = false; personSelection = nil }
                do {
                    let photo = try await next.loadPhoto()
                    guard session == model.sessionID else { return }
                    model.modelPhoto = photo
                    if fromPresets { showPresets = false }
                } catch {
                    guard session == model.sessionID else { return }
                    if fromPresets {
                        personImportError = error.localizedDescription
                    } else {
                        model.show(error)
                    }
                }
            }
        }
        .onChange(of: garmentSelection) { _, next in
            guard !next.isEmpty else { return }
            Task {
                importing = true
                defer { importing = false; garmentSelection = [] }
                var selected: [LocalPhoto] = []
                for item in next {
                    do { selected.append(try await item.loadPhoto()) }
                    catch { model.show(error) }
                }
                model.append(selected)
            }
        }
        .sheet(isPresented: $showPresets) {
            PresetsSheet(api: api, selection: $personSelection, importing: importing, importError: personImportError)
                .interactiveDismissDisabled(importing)
        }
        .sheet(item: $productPhoto) { photo in
            ProductEditor(api: api, current: nil, initialPhoto: photo) { _ in
                model.catalogChanged()
                model.notice = "已存入商品库。"
            }
        }
        .sheet(item: $productBatch) { batch in ProductBatchEditor(api: api, batch: batch) }
        .alert("开始一笔新试穿？", isPresented: $confirmSeparate) {
            Button("取消", role: .cancel) {}
            Button("开始新试穿", role: .destructive) { model.startSeparateTryOn() }
        } message: {
            Text("上一笔任务可能已经产生费用，仍可在历史里核对。继续出图会新建另一笔任务。")
        }
        .confirmationDialog("将参考图发送给第三方 AI", isPresented: $allowGeneration, titleVisibility: .visible) {
            Button("同意并生成") { Task { await model.submit() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这次选择的模特照和商品图将经工作台服务器发给万相媒体服务，用于生成从头到脚的全身试穿图。成片及本次使用的图片会加入工作台历史。请只上传你有权使用的图片。")
        }
    }

    private var personSection: some View {
        let pickerTitle = model.modelPhoto == nil ? "上传模特图" : "更换模特图"
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: "模特照片")
            layout {
                PhotoThumbnail(file: model.modelPhoto, ratio: 0.95, contentMode: .fit, placeholder: "person.crop.rectangle")
                    .frame(maxWidth: dynamicType.isAccessibilitySize ? 225 : 180)
                VStack(spacing: 8) {
                    PhotosPicker(selection: $personSelection, matching: .images, preferredItemEncoding: .current) {
                        Label(pickerTitle, systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(StudioButton(kind: .secondary))
                    Button {
                        personImportError = nil
                        showPresets = true
                    } label: {
                        Label("预设模特", systemImage: "person")
                    }
                    .buttonStyle(StudioButton(kind: .outline))
                    if model.modelPhoto != nil {
                        Button("移除模特照片", role: .destructive) { model.modelPhoto = nil }
                            .font(.caption)
                    }
                }
                .disabled(importing || model.busy)
            }
            .padding(12)
            .background(Studio.paper, in: RoundedRectangle(cornerRadius: Studio.radius))
        }
    }

    private var garmentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    SectionHeading(title: "商品参考图")
                    Spacer(minLength: 8)
                    libraryButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeading(title: "商品参考图")
                    libraryButton
                }
            }
            if !model.garments.isEmpty {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(model.garments) { photo in
                        PhotoThumbnail(file: photo)
                            .overlay(alignment: .topTrailing) {
                                Menu {
                                    Button("存入商品库", systemImage: "square.and.arrow.down") { productPhoto = photo }
                                    Button(role: .destructive) {
                                        model.garments.removeAll { $0.id == photo.id }
                                    } label: {
                                        Label("移除", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Studio.ink)
                                        .frame(width: 36, height: 36)
                                        .background(Studio.paper, in: Circle())
                                }
                                .padding(4)
                                .accessibilityLabel("商品图片操作")
                            }
                    }
                }
                Button("整套存入商品库（\(model.garments.count)）") {
                    productBatch = ProductBatch(photos: model.garments)
                }
                .buttonStyle(StudioButton(kind: .outline))
                .disabled(importing || model.busy)
            }
            if model.garments.count < model.maxGarments {
                PhotosPicker(
                    selection: $garmentSelection, maxSelectionCount: model.maxGarments - model.garments.count,
                    matching: .images, preferredItemEncoding: .current
                ) {
                    Label(importing ? "正在读取照片" : "上传商品图", systemImage: "plus")
                }
                .buttonStyle(StudioButton(kind: .outline))
                .disabled(importing || model.busy)
            }
        }
    }

    private var libraryButton: some View {
        Button {
            model.tab = .products
        } label: {
            Text("从商品库选取")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Studio.accent)
        }
        .disabled(model.busy)
    }
}

private struct PresetsSheet: View {
    let api: WorkspaceAPI
    @Binding var selection: PhotosPickerItem?
    let importing: Bool
    let importError: String?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var presets: [ModelPreset] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var saveMessage: String?
    @State private var presetName = ""
    @State private var askingName = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if loading {
                    ProgressView("加载模特…").padding(24)
                } else if let failure {
                    VStack {
                        StudioMessage(title: "模特库无法打开", icon: "person.crop.rectangle", detail: failure)
                        Button("重新加载") { Task { await load() } }.padding()
                    }
                } else if presets.isEmpty {
                    StudioMessage(title: "还没有预设模特", icon: "person.crop.rectangle")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 14) {
                        ForEach(presets) { preset in
                            Button {
                                Task {
                                    let previous = model.modelPhoto?.id
                                    await model.chooseModel(preset.asset)
                                    if previous != model.modelPhoto?.id { dismiss() }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    PhotoThumbnail(asset: preset.asset, api: api, ratio: 0.80)
                                    Text(preset.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(model.busy || importing || saving)
                        }
                    }
                    .padding(16)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if let message = importError ?? saveMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(Studio.accent)
                    }
                    PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
                        if importing {
                            ProgressView("读取模特照片…")
                                .tint(Studio.accent)
                        } else {
                            Label("从相册上传模特图", systemImage: "photo.on.rectangle")
                        }
                    }
                    .buttonStyle(StudioButton(kind: .secondary))
                    .disabled(importing || model.busy || saving)
                    if let photo = model.modelPhoto {
                        Button(saving ? "正在保存…" : "将当前照片存为预设模特") {
                            presetName = ""
                            saveMessage = nil
                            askingName = true
                        }
                        .buttonStyle(StudioButton(kind: .outline))
                        .disabled(importing || model.busy || saving || loading)
                        .alert("保存预设模特", isPresented: $askingName) {
                            TextField("模特名称", text: $presetName)
                            Button("保存") { Task { await save(photo) } }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("这张照片会保存到工作台，供下次试穿选用。")
                        }
                    }
                }
                .padding(16)
                .background(Studio.background)
            }
            .background(Studio.background)
            .navigationTitle("预设模特")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(importing || saving)
                }
            }
            .task { await load() }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save(_ photo: LocalPhoto) async {
        saving = true
        defer { saving = false }
        do {
            let preset = try await api.savePreset(name: presetName, photo: photo)
            if !presets.contains(where: { $0.id == preset.id }) { presets.append(preset) }
            saveMessage = "已保存到预设模特。"
        } catch {
            saveMessage = error.localizedDescription
        }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do { presets = try await api.presets() }
        catch is CancellationError {}
        catch { failure = error.localizedDescription }
    }
}
