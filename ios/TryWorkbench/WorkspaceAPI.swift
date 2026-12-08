import Foundation

struct Asset: Codable, Hashable, Identifiable, Sendable {
    let url: String
    let filename: String
    var id: String { url }
}

struct ModelPreset: Decodable, Identifiable, Sendable {
    let filename: String
    let label: String
    var id: String { filename }
    var asset: Asset {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        let component = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return Asset(url: "/api/v1/model-presets/\(component)", filename: filename)
    }
}

enum GarmentCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case top, bottom, shoes, dress, accessory, other
    var id: Self { self }
    var label: String {
        switch self {
        case .top: return "上衣"
        case .bottom: return "下装"
        case .shoes: return "鞋子"
        case .dress: return "连衣裙"
        case .accessory: return "配饰"
        case .other: return "其他"
        }
    }
}

struct Product: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let category: GarmentCategory
    let image: Asset
    let archived: Bool
}

struct HistoryItem: Decodable, Identifiable, Sendable {
    let id: String
    let createdAt: String
    let result: Asset
    let garmentCount: Int
    var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: createdAt) ?? ISO8601DateFormatter().date(from: createdAt)
    }
}

struct HistoryDetail: Decodable, Sendable {
    let id: String
    let result: Asset
    let model: Asset?
    let garments: [Asset]
}

struct TryOnJob: Decodable, Identifiable, Sendable {
    enum State: String, Decodable, Sendable {
        case queued, running, succeeded, failed, uncertain

        var isActive: Bool { self == .queued || self == .running }
        var label: String {
            switch self {
            case .queued: return "正在排队"
            case .running: return "正在生成"
            case .succeeded: return "生成完成"
            case .failed: return "生成失败"
            case .uncertain: return "等待核对生成状态"
            }
        }
    }

    let id: String
    let state: State
    let historyId: String?
    let message: String?
}

struct WorkspaceSession: Decodable, Sendable {
    let model: String
    let maxGarments: Int
}

struct HistoryPage: Decodable, Sendable {
    let items: [HistoryItem]
    let hasMore: Bool
}

enum WorkspaceError: LocalizedError, Equatable {
    case invalidServer
    case invalidPhoto
    case untrustedAsset
    case invalidResponse
    case server(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidServer: return "请输入工作台的 HTTPS 地址。"
        case .invalidPhoto: return "照片无法读取，请重新选择。"
        case .untrustedAsset: return "无法读取工作台之外的图片。"
        case .invalidResponse: return "服务器返回了无法读取的数据。"
        case .server(_, let message): return message
        }
    }
}

final class LocalPhoto: Identifiable, @unchecked Sendable {
    let id = UUID()
    let file: URL
    let filename: String
    let mimeType: String
    private let folder: URL

    init(copying source: URL, filename: String, mimeType: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let safeName = URL(fileURLWithPath: filename).lastPathComponent
        let name = safeName == "." || safeName == ".." || safeName == "/" || safeName.isEmpty ? "photo" : safeName
        let destination = folder.appendingPathComponent(name, isDirectory: false)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        self.folder = folder
        file = destination
        self.filename = name
        self.mimeType = mimeType
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

struct WorkspaceAPI: Sendable {
    static let defaultAddress = "https://try.jsnanshuo.com"
    let origin: URL
    private let token: String
    private let network: URLSession

    init(address: String, token: String) throws {
        let source = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: source),
              components.scheme?.lowercased() == "https", components.host != nil,
              components.user == nil, components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil, components.fragment == nil,
              let url = components.url else {
            throw WorkspaceError.invalidServer
        }
        origin = url
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 240
        network = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    func authorization() async throws -> WorkspaceSession {
        do {
            return try await json("/api/v1/mobile/session")
        } catch WorkspaceError.server(404, _) {
            throw WorkspaceError.server(404, "这个服务器还未部署 iOS 工作台接口。")
        }
    }

    func presets() async throws -> [ModelPreset] {
        try await json("/api/v1/model-presets")
    }

    func savePreset(name: String, photo: LocalPhoto) async throws -> ModelPreset {
        try await multipart("/api/v1/model-presets", method: "POST", fields: ["name": name], photos: [("image", photo)])
    }

    func products(includeArchived: Bool = false) async throws -> [Product] {
        try await json("/api/v1/workspace/products?include_archived=\(includeArchived)")
    }

    func history(offset: Int = 0) async throws -> HistoryPage {
        try await json("/api/v1/workspace/history?limit=30&offset=\(offset)")
    }

    func detail(_ id: String) async throws -> HistoryDetail {
        try await json("/api/v1/workspace/history/\(id)")
    }

    func jobs() async throws -> [TryOnJob] {
        struct Items: Decodable { let items: [TryOnJob] }
        let result: Items = try await json("/api/v1/mobile/jobs")
        return result.items
    }

    func job(_ id: UUID) async throws -> TryOnJob {
        try await json("/api/v1/mobile/jobs/\(id.uuidString.lowercased())")
    }

    func submit(id: UUID, model: LocalPhoto, garments: [LocalPhoto]) async throws -> TryOnJob {
        try await multipart(
            "/api/v1/mobile/jobs", method: "POST",
            fields: ["client_id": id.uuidString.lowercased(), "ai_consent": "true"],
            photos: [("model_image", model)] + garments.map { ("garment_images", $0) }
        )
    }

    func saveProduct(name: String, category: GarmentCategory, photo: LocalPhoto?, current: Product?, archived: Bool) async throws -> Product {
        var fields = ["name": name, "category": category.rawValue]
        if current != nil { fields["archived"] = String(archived) }
        let path = "/api/v1/workspace/products" + (current.map { "/" + $0.id } ?? "")
        return try await multipart(
            path, method: current == nil ? "POST" : "PATCH", fields: fields,
            photos: photo.map { [("image", $0)] } ?? []
        )
    }

    func photo(_ asset: Asset) async throws -> LocalPhoto {
        let (downloaded, response) = try await network.download(for: request(asset.url))
        defer { try? FileManager.default.removeItem(at: downloaded) }
        try verify(response, body: response is HTTPURLResponse && (response as? HTTPURLResponse)?.statusCode != 200
                   ? (try? Data(contentsOf: downloaded)) : nil)
        guard let type = response.mimeType, type.hasPrefix("image/") else { throw WorkspaceError.invalidPhoto }
        return try LocalPhoto(copying: downloaded, filename: asset.filename, mimeType: type)
    }

    private func request(_ path: String, method: String = "GET") throws -> URLRequest {
        guard path.hasPrefix("/api/v1/"), !path.contains("\\"),
              let url = URL(string: path, relativeTo: origin)?.absoluteURL,
              url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port,
              url.path.hasPrefix("/api/v1/") else {
            throw WorkspaceError.untrustedAsset
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func json<T: Decodable>(_ path: String) async throws -> T {
        let (data, response) = try await network.data(for: request(path))
        try verify(response, body: data)
        return try WorkspaceAPI.decode(T.self, data)
    }

    private func multipart<T: Decodable>(
        _ path: String, method: String, fields: [String: String], photos: [(String, LocalPhoto)]
    ) async throws -> T {
        let boundary = UUID().uuidString
        var urlRequest = try request(path, method: method)
        urlRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let body = try MultipartBody.build(boundary: boundary, fields: fields, photos: photos)
        defer { try? FileManager.default.removeItem(at: body) }
        let (data, response) = try await network.upload(for: urlRequest, fromFile: body)
        try verify(response, body: data)
        return try WorkspaceAPI.decode(T.self, data)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: data) }
        catch { throw WorkspaceError.invalidResponse }
    }

    private func verify(_ response: URLResponse, body: Data?) throws {
        struct ServerMessage: Decodable { let detail: String }
        guard let http = response as? HTTPURLResponse else { throw WorkspaceError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = body.flatMap { try? JSONDecoder().decode(ServerMessage.self, from: $0).detail }
            throw WorkspaceError.server(http.statusCode, message ?? "请求失败（\(http.statusCode)），请稍后再试。")
        }
    }
}

enum MultipartBody {
    static func build(boundary: String, fields: [String: String], photos: [(String, LocalPhoto)]) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
            throw WorkspaceError.invalidPhoto
        }
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: target) } }
        let writer = try FileHandle(forWritingTo: target)
        defer { try? writer.close() }
        func write(_ string: String) throws {
            try writer.write(contentsOf: Data(string.utf8))
        }
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        for (key, photo) in photos {
            let unsafe = CharacterSet(charactersIn: "\u{22}\u{5c}")
                .union(.controlCharacters)
            let name = photo.filename.components(separatedBy: unsafe).joined(separator: "_")
            try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"; filename=\"\(name)\"\r\n")
            try write("Content-Type: \(photo.mimeType)\r\n\r\n")
            let reader = try FileHandle(forReadingFrom: photo.file)
            defer { try? reader.close() }
            while let chunk = try reader.read(upToCount: 262_144), !chunk.isEmpty {
                try writer.write(contentsOf: chunk)
            }
            try write("\r\n")
        }
        try write("--\(boundary)--\r\n")
        finished = true
        return target
    }
}
