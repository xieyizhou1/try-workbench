import ImageIO
import SwiftUI
import UIKit

enum Studio {
    static let background = Color(red: 0.97, green: 0.96, blue: 0.94)
    static let paper = Color(red: 1, green: 0.997, blue: 0.985)
    static let ink = Color(red: 0.13, green: 0.11, blue: 0.10)
    static let muted = Color(red: 0.39, green: 0.35, blue: 0.32)
    static let border = Color(red: 0.87, green: 0.83, blue: 0.79)
    static let accent = Color(red: 0.61, green: 0.22, blue: 0.16)
    static let wash = Color(red: 0.95, green: 0.90, blue: 0.87)
    static let radius: CGFloat = 16
}

struct StudioButton: ButtonStyle {
    enum Kind { case primary, secondary, outline }
    var kind: Kind = .primary
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(kind == .primary ? Color.white : Studio.accent)
            .background(
                kind == .primary ? Studio.accent : kind == .secondary ? Studio.wash : Studio.paper,
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay {
                if kind == .outline {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Studio.border)
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.47)
    }
}

struct SectionHeading: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.title3.weight(.bold))
            .foregroundStyle(Studio.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

struct StudioMessage: View {
    let title: String
    let icon: String
    var detail: String? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            if let detail { Text(detail) }
        }
        .foregroundStyle(Studio.muted)
    }
}

struct PhotoThumbnail: View {
    var file: LocalPhoto?
    var asset: Asset?
    var api: WorkspaceAPI?
    var ratio: CGFloat = 1
    var contentMode: ContentMode = .fill
    var placeholder = "photo"
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Studio.wash
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    } else {
                        Image(systemName: failed ? "exclamationmark.circle" : placeholder)
                            .font(.title2)
                            .foregroundStyle(Studio.muted)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Studio.radius))
            .accessibilityHidden(true)
            .task(id: file?.id.uuidString ?? asset?.url) {
                image = nil
                failed = false
                do {
                    let source: LocalPhoto
                    if let file {
                        source = file
                    } else if let asset, let api {
                        source = try await api.photo(asset)
                    } else {
                        return
                    }
                    let rendering = await Task.detached(priority: .utility) { () -> Data? in
                        guard let input = CGImageSourceCreateWithURL(source.file as CFURL, nil),
                              let thumbnail = CGImageSourceCreateThumbnailAtIndex(input, 0, [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 1200,
                              ] as CFDictionary),
                              let result = CFDataCreateMutable(nil, 0),
                              let writer = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil)
                        else { return nil }
                        CGImageDestinationAddImage(writer, thumbnail, nil)
                        return CGImageDestinationFinalize(writer) ? result as Data : nil
                    }.value
                    guard !Task.isCancelled else { return }
                    image = rendering.flatMap { UIImage(data: $0) }
                    failed = image == nil
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
    }
}

struct JobStatusRow: View {
    let job: TryOnJob

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if job.state.isActive {
                ProgressView().tint(Studio.accent)
            } else {
                Image(systemName: job.state == .uncertain ? "questionmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(Studio.accent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(job.state.label).font(.subheadline.weight(.semibold))
                if let message = job.message {
                    Text(message).font(.footnote).foregroundStyle(Studio.muted)
                }
                if job.state == .failed || job.state == .uncertain {
                    Text("工作台编号 \(job.id)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(Studio.muted)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Studio.paper, in: RoundedRectangle(cornerRadius: Studio.radius))
        .accessibilityElement(children: .combine)
    }
}

struct ConnectScreen: View {
    let isSettings: Bool

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = WorkspaceAPI.defaultAddress
    @State private var code = ""
    @FocusState private var editingCode: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(isSettings ? "工作台设置" : "试穿工作台")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 8) {
                    Text("服务器地址").font(.subheadline.weight(.semibold))
                    TextField("https://", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("服务器地址")
                        .padding(12)
                        .background(Studio.paper, in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("工作台访问码").font(.subheadline.weight(.semibold))
                    SecureField("输入访问码", text: $code)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingCode)
                        .accessibilityLabel("工作台访问码")
                        .padding(12)
                        .background(Studio.paper, in: RoundedRectangle(cornerRadius: 10))
                }
                Button {
                    editingCode = false
                    Task {
                        let session = model.sessionID
                        await model.connect(address: address, code: code)
                        if isSettings && model.sessionID != session { dismiss() }
                    }
                } label: {
                    if model.busy { ProgressView().tint(.white) }
                    else { Text("连接工作台") }
                }
                .buttonStyle(StudioButton())
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                if isSettings {
                    Button("退出工作台", role: .destructive) {
                        model.signOut()
                        dismiss()
                    }
                    .disabled(model.busy)
                }
            }
            .foregroundStyle(Studio.ink)
            .padding(24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Studio.background.ignoresSafeArea())
        .onAppear { address = model.storedAddress }
        .presentationDragIndicator(.visible)
    }
}
