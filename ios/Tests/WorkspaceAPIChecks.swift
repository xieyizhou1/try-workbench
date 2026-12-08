import Foundation

@main
struct WorkspaceAPIChecks {
    static func main() throws {
        try decodeJobAndHistory()
        try validateServerAndPresets()
        try validateMultipart()
        print("3 Swift API checks passed")
    }

    private static func decodeJobAndHistory() throws {
        let job = try WorkspaceAPI.decode(
            TryOnJob.self,
            Data(#"{"id":"abc","state":"succeeded","history_id":"abc","message":null}"#.utf8)
        )
        try require(job.historyId == "abc" && !job.state.isActive, "Job state decoding")
        let history = try WorkspaceAPI.decode(
            HistoryPage.self,
            Data(#"{"items":[{"id":"abc","created_at":"2026-12-08T03:05:01.322+00:00","result":{"url":"/api/v1/workspace/images/result","filename":"look.png"},"garment_count":3}],"has_more":false}"#.utf8)
        )
        try require(!history.hasMore && history.items.first?.garmentCount == 3, "History list decoding")
        try require(history.items.first?.date != nil, "Timestamp with fractional seconds")
    }

    private static func validateServerAndPresets() throws {
        _ = try WorkspaceAPI(address: "https://try.example.com", token: "testing")
        for address in ["http://try.example.com", "https://user:pass@try.example.com", "https://try.example.com/other"] {
            do {
                _ = try WorkspaceAPI(address: address, token: "testing")
                throw Failure(description: "Insecure or invalid origin accepted")
            } catch WorkspaceError.invalidServer {}
        }
        let preset = try WorkspaceAPI.decode(
            ModelPreset.self, Data(#"{"filename":"灰色 #2.jpg","label":"灰色模特"}"#.utf8)
        )
        try require(preset.asset.url.contains("%23"), "Preset filename special characters")
        try require(preset.asset.url.hasPrefix("/api/v1/model-presets/"), "Preset route")
    }

    private static func validateMultipart() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: source)
        let reference = try LocalPhoto(copying: source, filename: "top\"\r\nnew.png", mimeType: "image/png")
        let body = try MultipartBody.build(
            boundary: "workbench", fields: ["client_id": "unique", "ai_consent": "true"],
            photos: [("model_image", reference), ("garment_images", reference), ("garment_images", reference)]
        )
        defer { try? FileManager.default.removeItem(at: body) }
        let data = try Data(contentsOf: body)
        let text = String(decoding: data, as: UTF8.self)
        try require(text.components(separatedBy: #"name="garment_images""#).count == 3, "Multiple garment file fields")
        try require(text.contains(#"name="ai_consent""#), "Consent sent with the form")
        try require(text.contains(#"filename="top___new.png""#), "Multipart filename sanitized")
        try require(text.contains("--workbench--\r\n"), "Closing multipart boundary")
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw Failure(description: description) }
    }

    private struct Failure: LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
}
