import CoreTransferable
import Foundation
import PhotosUI
import Security
import SwiftUI
import UniformTypeIdentifiers

struct ImportedPhoto: Transferable {
    let photo: LocalPhoto

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let url = received.file
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            return ImportedPhoto(photo: try LocalPhoto(copying: url, filename: url.lastPathComponent, mimeType: mime))
        }
    }
}

extension PhotosPickerItem {
    func loadPhoto() async throws -> LocalPhoto {
        guard let imported = try await loadTransferable(type: ImportedPhoto.self) else {
            throw WorkspaceError.invalidPhoto
        }
        return imported.photo
    }
}

private enum AccessCode {
    nonisolated static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.jsnanshuo.tryworkbench",
         kSecAttrAccount as String: "workspace-access"]
    }

    static func read() -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ code: String) -> Bool {
        let query = base
        let attributes = [kSecValueData as String: Data(code.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query.merging(attributes) { _, value in value }
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func clear() { SecItemDelete(base as CFDictionary) }
}

@MainActor
final class AppModel: ObservableObject {
    enum Tab: Hashable { case fitting, products, history }

    @Published var tab: Tab = .fitting
    @Published private(set) var api: WorkspaceAPI?
    @Published private(set) var maxGarments = 8
    @Published var modelPhoto: LocalPhoto?
    @Published var garments: [LocalPhoto] = []
    @Published private(set) var jobs: [TryOnJob] = []
    @Published private(set) var currentJob: TryOnJob?
    @Published private(set) var result: HistoryDetail?
    @Published private(set) var busy = false
    @Published var notice: String?
    @Published private(set) var sessionID = UUID()
    @Published private(set) var uncertainUpload = false
    @Published private(set) var catalogRevision = UUID()

    private var pendingID: UUID?
    private var requestID: UUID?
    private var dismissedUncertainID: String?
    private var restoreAttempted = false

    var storedAddress: String {
        UserDefaults.standard.string(forKey: "workspace.address") ?? WorkspaceAPI.defaultAddress
    }

    var generationBlocked: Bool {
        busy || currentJob?.state.isActive == true || currentJob?.state == .uncertain || modelPhoto == nil || garments.isEmpty
    }

    func restore() async {
        guard !restoreAttempted else { return }
        restoreAttempted = true
        guard let code = AccessCode.read() else { return }
        await connect(address: storedAddress, code: code)
    }

    func connect(address: String, code: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = try WorkspaceAPI(address: address, token: trimmed)
            let session = try await candidate.authorization()
            let saved = AccessCode.save(trimmed)
            if let api, api.origin != candidate.origin {
                modelPhoto = nil
                garments = []
                jobs = []
                currentJob = nil
                result = nil
                requestID = nil
                dismissedUncertainID = nil
                tab = .fitting
            }
            UserDefaults.standard.set(candidate.origin.absoluteString, forKey: "workspace.address")
            maxGarments = session.maxGarments
            sessionID = UUID()
            api = candidate
            let key = pendingKey(for: candidate)
            pendingID = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:))
            uncertainUpload = pendingID != nil
            await refreshJobs()
            if !saved, notice == nil {
                notice = "已连接工作台。访问码未能保存，下次打开 App 时需重新输入。"
            }
        } catch {
            if !(error is CancellationError) { notice = error.localizedDescription }
        }
    }

    func startSeparateTryOn() {
        guard let job = currentJob, job.state == .uncertain else { return }
        dismissedUncertainID = job.id
        currentJob = nil
        result = nil
    }

    func signOut() {
        AccessCode.clear()
        sessionID = UUID()
        api = nil
        modelPhoto = nil
        garments = []
        jobs = []
        currentJob = nil
        result = nil
        pendingID = nil
        requestID = nil
        dismissedUncertainID = nil
        uncertainUpload = false
        tab = .fitting
    }

    func show(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        if case WorkspaceError.server(401, _) = error {
            signOut()
        }
        notice = error.localizedDescription
    }

    func append(_ photos: [LocalPhoto]) {
        var fingerprints = Set(garments.map(\.fingerprint))
        let unique = photos.filter { fingerprints.insert($0.fingerprint).inserted }
        let available = max(0, maxGarments - garments.count)
        garments.append(contentsOf: unique.prefix(available))
        if unique.count > available { notice = "一次最多可选择 \(maxGarments) 件商品。" }
        else if unique.count < photos.count { notice = "已跳过重复的商品图。" }
    }

    func containsGarment(_ image: Asset) -> Bool {
        guard let storedID = image.url.split(separator: "/").last else { return false }
        return garments.contains { photo in
            storedID == photo.fingerprint.map { String(format: "%02x", $0) }.joined()
        }
    }

    func catalogChanged() { catalogRevision = UUID() }

    func addProducts(_ products: [Product]) async -> Bool {
        guard let api, !busy, !products.isEmpty else { return false }
        let newProducts = products.filter { !containsGarment($0.image) }
        guard !newProducts.isEmpty else {
            notice = "所选商品已经在试穿页。"
            return false
        }
        guard garments.count + newProducts.count <= maxGarments else {
            notice = "一次最多可选择 \(maxGarments) 件商品，当前已选 \(garments.count) 件。"
            return false
        }
        let session = sessionID
        busy = true
        defer { busy = false }
        do {
            let photos = try await loadPhotos(newProducts.map(\.image), from: api)
            guard sessionID == session else { return false }
            append(photos)
            tab = .fitting
            return true
        } catch {
            show(error)
            return false
        }
    }

    func chooseModel(_ asset: Asset) async {
        guard let api, !busy else { return }
        let session = sessionID
        busy = true
        defer { busy = false }
        do {
            let photo = try await api.photo(asset)
            if sessionID == session { modelPhoto = photo }
        } catch { show(error) }
    }

    @discardableResult
    func reuse(model person: Asset, garments assets: [Asset]) async -> Bool {
        guard let api, !busy, !assets.isEmpty else { return false }
        guard assets.count <= maxGarments else {
            notice = "这笔历史的商品数量超过当前工作台上限。"
            return false
        }
        let session = sessionID
        busy = true
        defer { busy = false }
        do {
            async let photo = api.photo(person)
            async let items = loadPhotos(assets, from: api)
            let (loadedPerson, loadedItems) = try await (photo, items)
            guard sessionID == session else { return false }
            modelPhoto = loadedPerson
            garments = loadedItems
            if currentJob?.state.isActive != true { result = nil }
            tab = .fitting
            return true
        } catch {
            show(error)
            return false
        }
    }

    func submit() async {
        guard let api, let modelPhoto, !generationBlocked else { return }
        let session = sessionID
        let retryID = pendingID
        let id = retryID ?? UUID()
        let photos = garments
        pendingID = id
        requestID = id
        UserDefaults.standard.set(id.uuidString, forKey: pendingKey(for: api))
        busy = true
        result = nil
        defer {
            if requestID == id { requestID = nil }
            busy = false
        }
        do {
            let job = try await api.submit(id: id, model: modelPhoto, garments: photos)
            guard sessionID == session else { return }
            acknowledge(job, api: api)
            await loadResultIfReady(job, api: api, session: session)
        } catch {
            guard sessionID == session else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                uncertainUpload = true
                return
            }
            if case WorkspaceError.server(let code, _) = error, [400, 401, 413, 415, 422, 429].contains(code) {
                if retryID == nil { clearPending(api) }
                show(error)
                return
            }

            if let job = try? await api.job(id), sessionID == session {
                acknowledge(job, api: api)
                await loadResultIfReady(job, api: api, session: session)
            } else {
                uncertainUpload = true
                notice = "上传结果尚未确认。可以先查看历史，再用同一任务编号重试。"
            }
        }
    }

    func refreshJobs(reportErrors: Bool = true) async {
        guard let api else { return }
        let session = sessionID
        do {
            let received = try await api.jobs()
            guard sessionID == session else { return }
            jobs = received
            if let pendingID, requestID != pendingID {
                if let found = received.first(where: { $0.id == pendingID.uuidString.lowercased() }) {
                    acknowledge(found, api: api)
                } else if let found = try? await api.job(pendingID), sessionID == session, self.pendingID == pendingID {
                    acknowledge(found, api: api)
                }
            }
            if let old = currentJob, let updated = received.first(where: { $0.id == old.id }) {
                currentJob = updated
            } else if currentJob == nil, let latest = received.first {
                if latest.state.isActive || (latest.state == .uncertain && latest.id != dismissedUncertainID) {
                    currentJob = latest
                }
            }
            if let currentJob { await loadResultIfReady(currentJob, api: api, session: session) }
        } catch {
            if case WorkspaceError.server(401, _) = error { show(error) }
            else if reportErrors { show(error) }
        }
    }

    func poll() async {
        while !Task.isCancelled {
            await refreshJobs(reportErrors: false)
            do { try await Task.sleep(for: .seconds(jobs.contains { $0.state.isActive } ? 3 : 12)) }
            catch { return }
        }
    }

    private func pendingKey(for api: WorkspaceAPI) -> String {
        "workspace.pending.\(api.origin.absoluteString)"
    }

    private func clearPending(_ api: WorkspaceAPI) {
        pendingID = nil
        uncertainUpload = false
        UserDefaults.standard.removeObject(forKey: pendingKey(for: api))
    }

    private func acknowledge(_ job: TryOnJob, api: WorkspaceAPI) {
        clearPending(api)
        currentJob = job
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }

    private func loadResultIfReady(_ job: TryOnJob, api: WorkspaceAPI, session: UUID) async {
        guard let historyId = job.historyId, job.state == .succeeded, result?.id != historyId else { return }
        do {
            let detail = try await api.detail(historyId)
            if sessionID == session, currentJob?.id == job.id { result = detail }
        } catch { show(error) }
    }

    private func loadPhotos(_ assets: [Asset], from api: WorkspaceAPI) async throws -> [LocalPhoto] {
        // Keep larger transfers and image decoding bounded on mobile connections.
        var photos: [LocalPhoto] = []
        for asset in assets {
            photos.append(try await api.photo(asset))
        }
        return photos
    }
}
