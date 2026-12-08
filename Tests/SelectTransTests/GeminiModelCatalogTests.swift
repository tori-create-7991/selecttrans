import Foundation
import Testing
@testable import SelectTrans

private actor ModelListTransport {
    struct Reply: Sendable { let status: Int; let body: String }
    var requests: [URLRequest] = []
    private var replies: [Reply]

    init(_ replies: [Reply]) { self.replies = replies }

    func load(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.badServerResponse) }
        let reply = replies.removeFirst()
        return (Data(reply.body.utf8), HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                                     httpVersion: nil, headerFields: nil)!)
    }
}

private actor DelayedCatalogResult {
    private var result: CheckedContinuation<[String], Never>?
    private var started: CheckedContinuation<Void, Never>?

    func fetch() async -> [String] {
        await withCheckedContinuation { continuation in
            result = continuation
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        if result != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func finish() {
        result?.resume(returning: ["gemini-old-key-model"])
        result = nil
    }
}

struct GeminiModelCatalogTests {
    @Test func modelListRequestKeepsAPIKeyOutOfURLAndEncodesPagination() {
        let request = GeminiModelCatalogClient.makeRequest(apiKey: "private-key", pageToken: "next+/= token")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "private-key")
        #expect(request.url?.absoluteString.contains("private-key") == false)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first { $0.name == "pageToken" }?.value == "next+/= token")
        #expect(query?.first { $0.name == "pageSize" }?.value == "1000")
    }

    @Test func followsPagesFiltersSpecializedModelsAndSortsNewModelsNumerically() async throws {
        let transport = ModelListTransport([
            .init(status: 200, body: #"{"models":[{"name":"models/gemini-3.9-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-3.10-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-4-flash-tts","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-4-flash-image","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-4-live","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-nano-banana-2.1","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-3.5-transcribe","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding-001","supportedGenerationMethods":["embedContent"]},{"name":"models/gemma-9","supportedGenerationMethods":["generateContent"]}],"nextPageToken":"page-2"}"#),
            .init(status: 200, body: #"{"models":[{"name":"models/gemini-9.1-flash-preview","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-3.10-flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-injected:generateContent?key=secret","supportedGenerationMethods":["generateContent"]}]}"#)
        ])
        let client = GeminiModelCatalogClient { try await transport.load($0) }
        let models = try await client.fetch(apiKey: "private-key")
        #expect(models == ["gemini-9.1-flash-preview", "gemini-3.10-flash", "gemini-3.9-flash"])
        let requests = await transport.requests
        #expect(requests.count == 2)
        if requests.count == 2 {
            let query = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first { $0.name == "pageToken" }?.value == "page-2")
            #expect(requests[1].value(forHTTPHeaderField: "x-goog-api-key") == "private-key")
        }
    }

    @Test func rejectsHTTPFailureWithoutDisplayingResponseSecrets() async {
        let transport = ModelListTransport([.init(status: 403, body: "private-key must not be displayed")])
        let client = GeminiModelCatalogClient { try await transport.load($0) }
        await #expect(throws: GeminiModelCatalogError.http(403)) { try await client.fetch(apiKey: "private-key") }
    }

    @Test func rejectsRepeatedPageTokens() async {
        let transport = ModelListTransport([
            .init(status: 200, body: #"{"models":[],"nextPageToken":"repeated"}"#),
            .init(status: 200, body: #"{"models":[],"nextPageToken":"repeated"}"#)
        ])
        let client = GeminiModelCatalogClient { try await transport.load($0) }
        await #expect(throws: GeminiModelCatalogError.invalidPagination) { try await client.fetch(apiKey: "key") }
    }

    @Test func emptyKeyMakesNoNetworkRequest() async {
        let transport = ModelListTransport([])
        let client = GeminiModelCatalogClient { try await transport.load($0) }
        await #expect(throws: GeminiModelCatalogError.missingAPIKey) { try await client.fetch(apiKey: " \n") }
        #expect(await transport.requests.isEmpty)
    }

    @Test func invalidJSONIsReportedAsAnInvalidResponse() async {
        let transport = ModelListTransport([.init(status: 200, body: "not JSON")])
        let client = GeminiModelCatalogClient { try await transport.load($0) }
        await #expect(throws: GeminiModelCatalogError.invalidResponse) { try await client.fetch(apiKey: "key") }
    }

    @Test func responseWithoutTextGenerationModelsIsReported() async {
        let transport = ModelListTransport([.init(status: 200, body: #"{"models":[{"name":"models/gemini-embedding-001","supportedGenerationMethods":["embedContent"]}]}"#)])
        let client = GeminiModelCatalogClient { try await transport.load($0) }
        await #expect(throws: GeminiModelCatalogError.noTextModels) { try await client.fetch(apiKey: "key") }
    }

    @Test @MainActor func cachedCatalogSurvivesFailureAndPreservesSavedSelections() async {
        let suite = "GeminiModelCatalogTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = GeminiModelCatalog(defaults: defaults) { _ in ["gemini-9-flash"] }
        await first.refresh(apiKey: "private-key")
        #expect(first.modelIDs == ["gemini-9-flash"])

        let offline = GeminiModelCatalog(defaults: defaults) { _ in throw URLError(.notConnectedToInternet) }
        await offline.refresh(apiKey: "private-key")
        #expect(offline.modelIDs == ["gemini-9-flash"])
        #expect(offline.options(including: ["gemini-old", "gemini-old"]) == ["gemini-9-flash", "gemini-old"])
        #expect(offline.errorMessage != nil)
        #expect(!offline.isLoading)
        #expect(!defaults.dictionaryRepresentation().description.contains("private-key"))
    }

    @Test @MainActor func newAPIKeyDoesNotInheritAnotherKeysCachedModels() async {
        let suite = "GeminiModelCatalogTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = GeminiModelCatalog(defaults: defaults) { key in
            if key == "first-key" { return ["gemini-first-key-model"] }
            throw URLError(.notConnectedToInternet)
        }
        await catalog.refresh(apiKey: "first-key")
        await catalog.refresh(apiKey: "second-key")
        #expect(catalog.modelIDs.isEmpty)
        #expect(catalog.errorMessage != nil)
    }

    @Test @MainActor func lateResponseForOldKeyCannotReplaceTheNewKeysModels() async {
        let suite = "GeminiModelCatalogTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let delayed = DelayedCatalogResult()
        let catalog = GeminiModelCatalog(defaults: defaults) { key in
            if key == "old-key" { return await delayed.fetch() }
            return ["gemini-new-key-model"]
        }
        let previous = Task { await catalog.refresh(apiKey: "old-key") }
        await delayed.waitUntilStarted()
        await catalog.refresh(apiKey: "new-key")
        await delayed.finish()
        await previous.value
        #expect(catalog.modelIDs == ["gemini-new-key-model"])
        #expect(catalog.errorMessage == nil)
        #expect(!catalog.isLoading)
    }
}
