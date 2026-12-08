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
                Button {
                    editor = EditorRoute()
                } label: {
                    Image(systemName: "plus").accessibilityLabel("新增商品")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(archived ? "查看在用商品" : "查看归档", systemImage: "archivebox") {
                        archived.toggle()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("商品库选项")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selection.isEmpty && !archived {
                Button("带入试穿（\(selection.count)）") {
                    let byID = Dictionary(uniqueKeysWithValues: products.filter { !$0.archived }.map { ($0.id, $0) })
                    let chosen = selection.compactMap { byID[$0] }
                    Task {
                        if await model.addProducts(chosen) { selection = [] }
                    }
                }
                .buttonStyle(StudioButton())
                .disabled(model.busy)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .background(Studio.background)
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editor) { route in
            ProductEditor(api: api, current: route.product) { product in
                products.removeAll { $0.id == product.id }
                products.insert(product, at: 0)
                if product.archived { selection.removeAll { $0 == product.id } }
            }
        }
    }

    private var visible: [Product] {
        products.filter {
            $0.archived == archived && (category == nil || $0.category == category)
                && (term.isEmpty || $0.name.localizedCaseInsensitiveContains(term))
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
                if product.archived {
                    editor = EditorRoute(product: product)
                } else if selected {
                    selection.removeAll { $0 == product.id }
                } else if selection.count + model.garments.count >= model.maxGarments {
                    model.notice = "一次最多可选择 \(model.maxGarments) 件商品。"
                } else {
                    selection.append(product.id)
                }
            } label: {
                PhotoThumbnail(asset: product.image, api: api)
                    .overlay(alignment: .topTrailing) {
                        if !product.archived {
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
                Button {
                    editor = EditorRoute(product: product)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 36, height: 32)
                }
                .accessibilityLabel("编辑\(product.name)")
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
            let available = Set(products.filter { !$0.archived }.map(\.id))
            selection.removeAll { !available.contains($0) }
        } catch is CancellationError {} catch {
            if case WorkspaceError.server(401, _) = error {
                model.show(error)
            } else {
                failure = error.localizedDescription
            }
        }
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
            let product = try await api.saveProduct(name: trimmed, category: category, photo: photo, current: current, archived: archived)
            onSave(product)
            dismiss()
        } catch {
            if case WorkspaceError.server(401, _) = error { model.show(error) }
            else { failure = error.localizedDescription }
        }
    }
}
