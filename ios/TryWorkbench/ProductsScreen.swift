import PhotosUI
import SwiftUI

struct ProductsScreen: View {
    let api: WorkspaceAPI

    @EnvironmentObject private var model: AppModel
    @State private var products: [Product] = []
    @State private var selection: [String] = []
    @State private var category: GarmentCategory?
    @State private var term = ""
    @State private var archived = false
    @State private var loading = true
    @State private var failure: String?
    @State private var editor: EditorRoute?
    @State private var preview: Product?
    @State private var sort = ProductSort.recent
    @State private var managing = false
    @State private var confirmingArchive = false
    @State private var updating = false
    @State private var pickingBatch = false
    @State private var batchSelection: [PhotosPickerItem] = []
    @State private var batch: ProductBatch?

    private enum ProductSort: String, CaseIterable, Identifiable {
        case recent = "最近更新", name = "商品名称", category = "商品分类"
        var id: Self { self }
    }

    private struct EditorRoute: Identifiable {
        let id = UUID()
        var product: Product?
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                searchField
                filters
                if loading && products.isEmpty {
                    ProgressView("加载商品…").padding(25)
                } else if let failure {
                    StudioMessage(title: "商品库无法打开", icon: "exclamationmark.circle", detail: failure)
                    Button("重新加载") { Task { await load() } }.buttonStyle(StudioButton(kind: .outline))
                } else if visible.isEmpty {
                    StudioMessage(
                        title: archived ? "没有归档商品" : "没有符合条件的商品", icon: "tshirt",
                        detail: term.isEmpty && category == nil && !archived ? "点右上角添加商品图。" : nil
                    )
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 12)], spacing: 12) {
                        ForEach(visible) { product in productCard(product) }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Studio.background.ignoresSafeArea())
        .navigationTitle("商品库")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("新增单件商品", systemImage: "plus") { editor = EditorRoute() }
                    Button("从相册批量导入", systemImage: "photo.on.rectangle.angled") { pickingBatch = true }
                } label: {
                    Image(systemName: "plus").accessibilityLabel("新增商品")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(archived ? "查看在用商品" : "查看归档", systemImage: "archivebox") {
                        archived.toggle()
                        selection = []
                    }
                    Button(managing ? "结束批量管理" : "批量管理", systemImage: "checklist") {
                        managing.toggle()
                        selection = []
                    }
                    Picker("排序", selection: $sort) {
                        ForEach(ProductSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("商品库选项")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selection.isEmpty && (managing || !archived) {
                Button(managing ? "\(archived ? "恢复" : "归档")所选（\(selection.count)）" : "带入试穿（\(selection.count)）") {
                    if managing {
                        confirmingArchive = true
                    } else {
                        let byID = Dictionary(uniqueKeysWithValues: products.filter { !$0.archived }.map { ($0.id, $0) })
                        let chosen = selection.compactMap { byID[$0] }
                        Task {
                            if await model.addProducts(chosen) { selection = [] }
                        }
                    }
                }
                .buttonStyle(StudioButton())
                .disabled(model.busy || updating)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .background(Studio.background)
            }
        }
        .task(id: model.catalogRevision) { await load() }
        .refreshable { await load() }
        .alert(archived ? "恢复所选商品？" : "归档所选商品？", isPresented: $confirmingArchive) {
            Button("取消", role: .cancel) {}
            Button(archived ? "恢复" : "归档") { Task { await archiveSelection() } }
        } message: {
            Text("将更新 \(selection.count) 件商品。试穿历史中的原图会保留。")
        }
        .photosPicker(isPresented: $pickingBatch, selection: $batchSelection, maxSelectionCount: 8,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: batchSelection) { _, items in
            guard !items.isEmpty else { return }
            Task {
                defer { batchSelection = [] }
                do {
                    var photos: [LocalPhoto] = []
                    for item in items { photos.append(try await item.loadPhoto()) }
                    batch = ProductBatch(photos: photos)
                } catch { model.show(error) }
            }
        }
        .sheet(item: $batch) { batch in
            ProductBatchEditor(api: api, batch: batch)
        }
        .sheet(item: $preview) { product in
            ProductPreview(api: api, product: product)
        }
        .sheet(item: $editor) { route in
            ProductEditor(api: api, current: route.product) { product in
                products.removeAll { $0.id == product.id }
                products.insert(product, at: 0)
                if product.archived != archived { selection.removeAll { $0 == product.id } }
            }
        }
    }

    private var visible: [Product] {
        let filtered = products.filter {
            $0.archived == archived && (category == nil || $0.category == category)
                && (term.isEmpty || $0.name.localizedCaseInsensitiveContains(term))
        }
        switch sort {
        case .recent: return filtered.sorted { ($0.updatedAt ?? "", $0.id) > ($1.updatedAt ?? "", $1.id) }
        case .name: return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .category:
            return filtered.sorted {
                $0.category == $1.category
                    ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    : $0.category.label.localizedStandardCompare($1.category.label) == .orderedAscending
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(Studio.muted)
            TextField("搜索商品", text: $term)
                .accessibilityLabel("搜索商品")
                .submitLabel(.search)
        }
        .padding(12)
        .background(Studio.wash, in: RoundedRectangle(cornerRadius: 10))
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                filter("全部", value: nil)
                ForEach(GarmentCategory.allCases) { filter($0.label, value: $0) }
            }
        }.scrollIndicators(.hidden)
    }

    private func filter(_ title: String, value: GarmentCategory?) -> some View {
        Button {
            category = value
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .foregroundStyle(category == value ? Color.white : Studio.ink)
                .background(category == value ? Studio.accent : Studio.paper, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(category == value ? .isSelected : [])
    }

    private func productCard(_ product: Product) -> some View {
        let selected = selection.contains(product.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if selected {
                    selection.removeAll { $0 == product.id }
                } else if managing {
                    if selection.count < 100 { selection.append(product.id) }
                    else { model.notice = "每次最多管理 100 件商品。" }
                } else if product.archived {
                    editor = EditorRoute(product: product)
                } else if model.containsGarment(product.image) {
                    model.notice = "这张商品图已经在试穿页。"
                } else if selection.count + model.garments.count >= model.maxGarments {
                    model.notice = "一次最多可选择 \(model.maxGarments) 件商品。"
                } else {
                    selection.append(product.id)
                }
            } label: {
                PhotoThumbnail(asset: product.image, api: api)
                    .overlay(alignment: .topTrailing) {
                        if managing || !product.archived {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(selected ? Studio.accent : Studio.muted)
                                .padding(3)
                                .background(Studio.paper, in: Circle())
                                .padding(6)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(product.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(product.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(product.category.label).font(.caption).foregroundStyle(Studio.muted)
                }
                Spacer(minLength: 2)
                Menu {
                    Button("查看大图", systemImage: "arrow.up.left.and.arrow.down.right") { preview = product }
                    Button("编辑商品", systemImage: "pencil") { editor = EditorRoute(product: product) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 36, height: 32)
                }
                .accessibilityLabel("\(product.name)的商品操作")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
        .background(Studio.paper, in: RoundedRectangle(cornerRadius: Studio.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Studio.radius)
                .strokeBorder(selected ? Studio.accent : Studio.border, lineWidth: selected ? 1.5 : 0.6)
                .allowsHitTesting(false)
        }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            products = try await api.products(includeArchived: true)
            let available = Set(products.filter { $0.archived == archived }.map(\.id))
            selection.removeAll { !available.contains($0) }
        } catch is CancellationError {} catch {
            if case WorkspaceError.server(401, _) = error {
                model.show(error)
            } else {
                failure = error.localizedDescription
            }
        }
    }

    private func archiveSelection() async {
        guard !updating, !selection.isEmpty else { return }
        updating = true
        defer { updating = false }
        do {
            try await api.setProductsArchived(selection, archived: !archived)
            selection = []
            managing = false
            await load()
        } catch { model.show(error) }
    }
}

private struct ProductPreview: View {
    let api: WorkspaceAPI
    let product: Product
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                PhotoThumbnail(asset: product.image, api: api, ratio: 0.85, contentMode: .fit)
                    .padding()
                Text(product.category.label).foregroundStyle(Studio.muted)
            }
            .background(Studio.background)
            .navigationTitle(product.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

struct ProductBatch: Identifiable {
    let id = UUID()
    let photos: [LocalPhoto]
}

struct ProductBatchEditor: View {
    let api: WorkspaceAPI
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [ProductDraft]
    @State private var saving = false
    @State private var failure: String?

    init(api: WorkspaceAPI, batch: ProductBatch) {
        self.api = api
        _drafts = State(initialValue: batch.photos.map(ProductDraft.init))
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach($drafts) { $draft in
                    Section {
                        HStack(spacing: 14) {
                            PhotoThumbnail(file: draft.photo, contentMode: .fit).frame(width: 64)
                            TextField("商品名称", text: $draft.name)
                        }
                        Picker("分类", selection: $draft.category) {
                            ForEach(GarmentCategory.allCases) { Text($0.label).tag($0) }
                        }
                    }
                }
                if let failure { Text(failure).foregroundStyle(Studio.accent) }
            }
            .navigationTitle("批量入库（\(drafts.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "正在保存…" : "全部保存") { Task { await save() } }
                        .disabled(saving || drafts.contains { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        failure = nil
        defer { saving = false }
        do {
            let result = try await api.saveProducts(drafts)
            model.catalogChanged()
            dismiss()
            let archived = result.existing.filter(\.archived).count
            var message = "已入库 \(result.added.count) 件，跳过 \(result.existing.count) 张重复商品图。"
            if archived > 0 { message += "其中 \(archived) 件已归档，可在商品库恢复。" }
            model.notice = message
        } catch { failure = error.localizedDescription }
    }
}

struct ProductEditor: View {
    let api: WorkspaceAPI
    let current: Product?
    var initialPhoto: LocalPhoto? = nil
    let onSave: (Product) -> Void

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var category: GarmentCategory = .other
    @State private var photo: LocalPhoto?
    @State private var selection: PhotosPickerItem?
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("商品信息") {
                    TextField("商品名称", text: $name)
                    Picker("分类", selection: $category) {
                        ForEach(GarmentCategory.allCases) { Text($0.label).tag($0) }
                    }
                }
                Section("商品图片") {
                    if photo != nil || current != nil {
                        PhotoThumbnail(file: photo, asset: current?.image, api: api)
                            .frame(maxWidth: 180)
                    }
                    PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
                        Label(photo == nil && current == nil ? "选择图片" : "替换图片", systemImage: "photo.on.rectangle")
                    }.disabled(busy)
                }
                if let failure {
                    Text(failure).foregroundStyle(Studio.accent)
                }
                if let current {
                    Button(current.archived ? "恢复商品" : "归档商品") {
                        Task { await save(archived: !current.archived) }
                    }.disabled(busy || trimmed.isEmpty)
                }
            }
            .navigationTitle(current == nil ? "新增商品" : "编辑商品")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save(archived: current?.archived ?? false) } }
                        .disabled(busy || trimmed.isEmpty || (current == nil && photo == nil))
                }
            }
            .onAppear {
                name = current?.name ?? initialPhoto.map { URL(fileURLWithPath: $0.filename).deletingPathExtension().lastPathComponent } ?? ""
                category = current?.category ?? .other
                photo = initialPhoto
            }
            .onChange(of: selection) { _, next in
                guard let next else { return }
                Task {
                    busy = true
                    failure = nil
                    defer { busy = false; selection = nil }
                    do { photo = try await next.loadPhoto() }
                    catch { failure = error.localizedDescription }
                }
            }
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save(archived: Bool) async {
        guard !busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let product: Product
            if current == nil, let photo {
                var draft = ProductDraft(photo: photo)
                draft.name = trimmed
                draft.category = category
                let result = try await api.saveProducts([draft])
                guard let added = result.added.first else {
                    failure = result.existing.contains(where: \.archived)
                        ? "这张图已归档，可以在商品库恢复。"
                        : "这张图已在商品库，无需重复保存。"
                    return
                }
                product = added
            } else {
                product = try await api.saveProduct(name: trimmed, category: category, photo: photo, current: current, archived: archived)
            }
            onSave(product)
            dismiss()
        } catch {
            if case WorkspaceError.server(401, _) = error { model.show(error) }
            else { failure = error.localizedDescription }
        }
    }
}
