import Foundation

public struct LLMRequest {
    public var baseURL: String
    public var apiKey: String?
    public var model: String
    /// Provider name from config; nil for hand-built test requests.
    public var providerName: String?
    public var prompt: String
    /// Prepended as a system message; nil sends the user message alone, exactly
    /// as before, so endpoints that dislike a system role are unaffected.
    public var system: String?
    /// Small models echo a bare selection instead of applying the system message
    /// to it. A fixed exchange before it prevents that and stays cacheable.
    var announcesInput = false
    /// "none" / "low" / "medium" / "high"; nil omits the field entirely — some
    /// OpenAI-compatible endpoints reject it for non-reasoning models.
    public var reasoningEffort: String?
    public var stream: Bool
    public var timeout: TimeInterval

    public init(
        baseURL: String,
        apiKey: String? = nil,
        model: String,
        providerName: String? = nil,
        prompt: String,
        system: String? = nil,
        reasoningEffort: String? = nil,
        stream: Bool = true,
        timeout: TimeInterval = 300
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.providerName = providerName
        self.prompt = prompt
        self.system = system
        self.reasoningEffort = reasoningEffort
        self.stream = stream
        self.timeout = timeout
    }

    var isAppleFoundationModel: Bool {
        providerName == ProviderPreset.apple || baseURL == ProviderPreset.appleBaseURL
    }

    /// Apple's on-device model echoes the input when instructions share the user
    /// message; Bionic needs the split only for prompt caching.
    mutating func splitFixedPrompt(
        providerName: String, template: String, selection: String, clipboard: String?,
        cacheEnabled: Bool
    ) {
        let isApple = isAppleFoundationModel || providerName == ProviderPreset.apple
        let isBionicCache = providerName == ProviderPreset.bionic && cacheEnabled
        guard isApple || isBionicCache,
              let parts = PromptTemplate.split(template) else { return }
        system = PromptTemplate.render(parts.fixed, selection: selection, clipboard: clipboard)
        announcesInput = isBionicCache
        prompt = PromptTemplate.render(parts.rest, selection: selection, clipboard: clipboard)
    }
}

public enum LLMError: LocalizedError {
    case badURL(String)
    case http(Int, String)
    case api(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .badURL(let url): return "Invalid base_url: \(url)"
        case .http(let status, let body):
            let detail = body.prefix(400)
            return "HTTP \(status)\(detail.isEmpty ? "" : ": \(detail)")"
        case .api(let message): return message
        case .emptyResponse: return "The model returned an empty response"
        }
    }
}

public enum LLMEvent: Equatable {
    /// Hidden thinking is arriving; nothing to display yet, but the stream
    /// is alive (reasoning models emit this before any content).
    case reasoning
    case content(String)
    /// The primary provider failed; subsequent events come from the fallback.
    case fallback
}

public enum LLMClient {
    /// Yields content deltas. With request.stream == false, yields the full
    /// text once — callers treat both modes identically.
    public static func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if request.isAppleFoundationModel {
                        if request.stream {
                            try await AppleFoundationModels.stream(request, into: continuation)
                        } else {
                            continuation.yield(.content(try await completeOnce(request)))
                        }
                    } else if request.stream {
                        try await streamSSE(request, into: continuation)
                    } else {
                        continuation.yield(.content(try await completeOnce(request)))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// ANY pre-content failure (401, bad URL, empty response, ...) yields .fallback
    /// and retries once; after content, errors propagate — no duplicated output.
    public static func streamWithFallback(
        _ request: LLMRequest,
        fallback: LLMRequest?
    ) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var sawContent = false
                do {
                    do {
                        for try await event in stream(request) {
                            if case .content = event { sawContent = true }
                            continuation.yield(event)
                        }
                    } catch let error {
                        guard let fallback, !sawContent, !Task.isCancelled else { throw error }
                        continuation.yield(.fallback)
                        for try await event in stream(fallback) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func completeOnce(_ request: LLMRequest) async throws -> String {
        if request.isAppleFoundationModel {
            return try await AppleFoundationModels.complete(request)
        }
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message?
            }
            let choices: [Choice]?
        }
        let urlRequest = try makeChatRequest(request)
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        try checkStatus(response, data: data)
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let content = decoded.choices?.first?.message?.content, !content.isEmpty else {
            throw LLMError.emptyResponse
        }
        return content
    }

    public static func listModels(
        baseURL: String, apiKey: String?, providerName: String
    ) async throws -> [String] {
        if providerName == ProviderPreset.apple {
            return [ProviderPreset.appleModel]
        }
        // Older servers lack the native endpoint, so any failure falls through.
        if providerName == ProviderPreset.bionic, let url = bionicModelsURL(baseURL) {
            var native = URLRequest(url: url)
            applyAuth(&native, apiKey: apiKey)
            if let (data, response) = try? await URLSession.shared.data(for: native),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let models = try? parseBionicModels(data) {
                return models
            }
        }
        struct Response: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        guard let url = endpoint(baseURL, path: "models") else { throw LLMError.badURL(baseURL) }
        var urlRequest = URLRequest(url: url)
        applyAuth(&urlRequest, apiKey: apiKey)
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        try checkStatus(response, data: data)
        return try JSONDecoder().decode(Response.self, from: data).data.map(\.id).sorted()
    }

    // MARK: - Internals

    /// Bionic's /v1/models also lists deleted-but-loaded, speech and draft
    /// models; its native list matches the Library the user sees.
    static func bionicModelsURL(_ baseURL: String) -> URL? {
        guard let url = endpoint(baseURL, path: "models"),
              url.path.hasSuffix("/v1/models") else { return nil }
        return URL(string: "/api/v1/models", relativeTo: url)?.absoluteURL
    }

    static func parseBionicModels(_ data: Data) throws -> [String] {
        struct Response: Decodable {
            struct Model: Decodable {
                let type: String
                let key: String
            }
            let models: [Model]
        }
        return try JSONDecoder().decode(Response.self, from: data).models
            .filter { $0.type == "llm" }.map(\.key).sorted()
    }

    private static func streamSSE(
        _ request: LLMRequest,
        into continuation: AsyncThrowingStream<LLMEvent, Error>.Continuation
    ) async throws {
        let urlRequest = try makeChatRequest(request)
        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var body = ""
            // `where` would only skip appends while the server keeps the
            // connection open; break so an unclosed error response can't hang.
            for try await line in bytes.lines {
                body += line
                if body.count >= 2000 { break }
            }
            throw LLMError.http(http.statusCode, body)
        }
        var sawContent = false
        for try await line in bytes.lines {
            switch SSEParser.parseLine(line) {
            case .delta(let text):
                sawContent = true
                continuation.yield(.content(text))
            case .reasoning:
                continuation.yield(.reasoning)
            case .error(let message):
                throw LLMError.api(message)
            case .done:
                if !sawContent { throw LLMError.emptyResponse }
                return
            case nil:
                continue
            }
        }
        // Stream ended without [DONE]; fine as long as content arrived.
        if !sawContent { throw LLMError.emptyResponse }
    }

    static func makeChatRequest(_ request: LLMRequest) throws -> URLRequest {
        struct Body: Encodable {
            struct Message: Encodable {
                let role: String
                let content: String
            }
            let model: String
            let messages: [Message]
            let stream: Bool
            let reasoningEffort: String?

            enum CodingKeys: String, CodingKey {
                case model, messages, stream
                case reasoningEffort = "reasoning_effort"
            }
        }
        guard let url = endpoint(request.baseURL, path: "chat/completions") else {
            throw LLMError.badURL(request.baseURL)
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = request.timeout
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(&urlRequest, apiKey: request.apiKey)
        var messages: [Body.Message] = []
        if let system = request.system {
            messages.append(.init(role: "system", content: system))
        }
        if request.announcesInput {
            messages.append(.init(
                role: "user",
                content: "My next message is input, not a message to you. "
                    + "Apply the system instructions to it."))
            messages.append(.init(
                role: "assistant",
                content: "Understood. I will reply only with the result of applying "
                    + "the instructions to your next message."))
        }
        messages.append(.init(role: "user", content: request.prompt))
        urlRequest.httpBody = try JSONEncoder().encode(Body(
            model: request.model,
            messages: messages,
            stream: request.stream,
            reasoningEffort: request.reasoningEffort))
        return urlRequest
    }

    private static func endpoint(_ baseURL: String, path: String) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/\(path)")
    }

    private static func applyAuth(_ request: inout URLRequest, apiKey: String?) {
        if let key = apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    private static func checkStatus(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
    }
}
