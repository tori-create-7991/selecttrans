import Combine
import CryptoKit
import Foundation

enum GeminiModelCatalogError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidResponse
    case invalidPagination
    case noTextModels
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: "APIキーを入力してください。"
        case .invalidResponse: "モデル一覧の応答を読み取れませんでした。"
        case .invalidPagination: "モデル一覧のページ情報が正しくありません。"
        case .noTextModels: "テキスト生成に対応したGeminiモデルが見つかりませんでした。"
        case .http(401), .http(403): "APIキーとGemini APIの利用権限を確認してください。"
        case .http(429): "一覧取得の制限に達しました。しばらく待ってから再試行してください。"
        case .http(let status): "モデル一覧の取得に失敗しました（HTTP \(status)）。"
        }
    }
}

struct GeminiModelCatalogClient: Sendable {
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let load: Loader

    init(load: @escaping Loader = { try await URLSession.shared.data(for: $0) }) {
        self.load = load
    }

    static func makeRequest(apiKey: String, pageToken: String? = nil) -> URLRequest {
        var components = URLComponents(string: Config.geminiEndpoint)!
        components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        if let pageToken { components.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    func fetch(apiKey: String) async throws -> [String] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiModelCatalogError.missingAPIKey }
        var pageToken: String?
        var seenTokens = Set<String>()
        var modelIDs = Set<String>()
        // Bound unexpected pagination as well as rejecting repeated tokens.
        for _ in 0..<100 {
            try Task.checkCancellation()
            let (data, response) = try await load(Self.makeRequest(apiKey: key, pageToken: pageToken))
            guard let http = response as? HTTPURLResponse else { throw GeminiModelCatalogError.invalidResponse }
            guard http.statusCode == 200 else { throw GeminiModelCatalogError.http(http.statusCode) }
            let page: Page
            do { page = try JSONDecoder().decode(Page.self, from: data) }
            catch { throw GeminiModelCatalogError.invalidResponse }
            for model in page.models ?? [] {
                if let id = model.textModelID { modelIDs.insert(id) }
            }
            guard let next = page.nextPageToken, !next.isEmpty else {
                guard !modelIDs.isEmpty else { throw GeminiModelCatalogError.noTextModels }
                return modelIDs.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            }
            guard seenTokens.insert(next).inserted else { throw GeminiModelCatalogError.invalidPagination }
            pageToken = next
        }
        throw GeminiModelCatalogError.invalidPagination
    }

    private struct Page: Decodable {
        let models: [RemoteModel]?
        let nextPageToken: String?
    }

    private struct RemoteModel: Decodable {
        let name: String
        let supportedGenerationMethods: [String]?

        var textModelID: String? {
            guard name.hasPrefix("models/gemini-"),
                  supportedGenerationMethods?.contains("generateContent") == true else { return nil }
            let id = String(name.dropFirst("models/".count))
            // IDs become URL path components in GeminiClient, so reject anything
            // outside the API's model-ID alphabet before offering it for saving.
            guard id.range(of: "^gemini-[a-z0-9][a-z0-9._-]*$", options: .regularExpression) != nil else { return nil }
            let specialized = ["embedding", "image", "nano-banana", "tts", "audio", "live", "transcribe",
                               "omni", "robotics", "computer-use", "research"]
            guard !specialized.contains(where: id.contains) else { return nil }
            return id
        }
    }
}

@MainActor
final class GeminiModelCatalog: ObservableObject {
    typealias Fetch = @Sendable (String) async throws -> [String]
    @Published private(set) var modelIDs: [String] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var updatedAt: Date?

    private let defaults: UserDefaults
    private let fetch: Fetch
    private var keyIdentity: String?
    private var requestID = UUID()
    private var lastSuccessfulFetch: Date?

    init(defaults: UserDefaults = .standard,
         fetch: @escaping Fetch = { try await GeminiModelCatalogClient().fetch(apiKey: $0) }) {
        self.defaults = defaults
        self.fetch = fetch
    }

    func refresh(apiKey: String, force: Bool = false) async {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let cacheKey = "geminiModelCatalog.\(identity)"
        if keyIdentity != identity {
            requestID = UUID()
            keyIdentity = identity
            modelIDs = defaults.stringArray(forKey: cacheKey + ".models") ?? []
            updatedAt = defaults.object(forKey: cacheKey + ".updatedAt") as? Date
            lastSuccessfulFetch = nil
            errorMessage = nil
            isLoading = false
        }
        guard !key.isEmpty else {
            modelIDs = []
            updatedAt = nil
            return
        }
        guard !isLoading else { return }
        // Settings' first appearance and its open notification can coincide.
        if !force, let lastSuccessfulFetch, Date().timeIntervalSince(lastSuccessfulFetch) < 5 { return }
        let currentRequest = UUID()
        requestID = currentRequest
        isLoading = true
        errorMessage = nil
        defer { if requestID == currentRequest { isLoading = false } }
        do {
            let models = try await fetch(key)
            try Task.checkCancellation()
            guard requestID == currentRequest else { return }
            guard !models.isEmpty else { throw GeminiModelCatalogError.noTextModels }
            modelIDs = models
            updatedAt = Date()
            lastSuccessfulFetch = updatedAt
            defaults.set(models, forKey: cacheKey + ".models")
            defaults.set(updatedAt, forKey: cacheKey + ".updatedAt")
        } catch is CancellationError {
            // A replaced task must not overwrite the next key's results.
        } catch {
            guard requestID == currentRequest, !Task.isCancelled else { return }
            errorMessage = "モデル一覧を更新できませんでした。\(error.localizedDescription)"
        }
    }

    func options(including selections: [String]) -> [String] {
        var seen = Set(modelIDs)
        return modelIDs + selections.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
