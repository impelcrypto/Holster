import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device Apple Foundation Models provider. The OS picks the model variant
/// (Core or Core Advanced); the only selectable model ID is "system".
enum AppleFoundationModels {
    struct Status: Equatable {
        let isAvailable: Bool
        let modelName: String
        let parameters: String?
        let contextSize: Int?
        let message: String
    }

    static func status() -> Status {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                let name: String
                var parameters: String?
                if #available(macOS 27.0, *) {
                    name = model.variant.displayName
                    if model.variant == .coreAdvanced3 {
                        parameters = "20B sparse (1–4B active)"
                    } else if model.variant == .core3 {
                        parameters = "3B dense"
                    }
                } else {
                    name = "Apple Foundation Model"
                }
                return Status(
                    isAvailable: true,
                    modelName: name,
                    parameters: parameters,
                    contextSize: model.contextSize,
                    message: "Available on this Mac")
            case .unavailable(.deviceNotEligible):
                return Status(
                    isAvailable: false,
                    modelName: "",
                    parameters: nil,
                    contextSize: nil,
                    message: "This Mac does not support Apple Intelligence")
            case .unavailable(.appleIntelligenceNotEnabled):
                return Status(
                    isAvailable: false,
                    modelName: "",
                    parameters: nil,
                    contextSize: nil,
                    message: "Turn on Apple Intelligence in System Settings")
            case .unavailable(.modelNotReady):
                return Status(
                    isAvailable: false,
                    modelName: "",
                    parameters: nil,
                    contextSize: nil,
                    message: "Apple Intelligence is still getting ready")
            @unknown default:
                return Status(
                    isAvailable: false,
                    modelName: "",
                    parameters: nil,
                    contextSize: nil,
                    message: "Apple Foundation Models is unavailable")
            }
        }
        #endif
        return Status(
            isAvailable: false,
            modelName: "",
            parameters: nil,
            contextSize: nil,
            message: "Requires macOS 26 or later")
    }

    static func stream(
        _ request: LLMRequest,
        into continuation: AsyncThrowingStream<LLMEvent, Error>.Continuation
    ) async throws {
        try validateModel(request)
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            try requireAvailability()
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: request.system)
            var previous = ""
            for try await snapshot in session.streamResponse(to: request.prompt) {
                try Task.checkCancellation()
                let current = snapshot.content
                if let delta = delta(previous: previous, current: current) {
                    continuation.yield(.content(delta))
                }
                if current.hasPrefix(previous) { previous = current }
            }
            guard !previous.isEmpty else { throw LLMError.emptyResponse }
            return
        }
        #endif
        throw LLMError.api(status().message)
    }

    static func complete(_ request: LLMRequest) async throws -> String {
        try validateModel(request)
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            try requireAvailability()
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: request.system)
            let response = try await session.respond(to: request.prompt)
            guard !response.content.isEmpty else { throw LLMError.emptyResponse }
            return response.content
        }
        #endif
        throw LLMError.api(status().message)
    }

    /// FoundationModels snapshots contain the whole text so far, while Holster
    /// streams deltas into RunViewModel.append.
    static func delta(previous: String, current: String) -> String? {
        guard current.hasPrefix(previous), current.count > previous.count else { return nil }
        return String(current.dropFirst(previous.count))
    }

    /// The result panel shows the readable on-device model name instead of "system".
    static func modelDisplayName(model: String, providerName: String?) -> String {
        guard providerName == ProviderPreset.apple, model == ProviderPreset.appleModel else {
            return model
        }
        let name = status().modelName
        return name.isEmpty ? model : "\(name) (\(model))"
    }

    private static func validateModel(_ request: LLMRequest) throws {
        guard request.model.trimmingCharacters(in: .whitespaces).lowercased()
            == ProviderPreset.appleModel else {
            throw LLMError.api(
                "Apple Foundation Models supports only the on-device model \"\(ProviderPreset.appleModel)\"")
        }
    }

    private static func requireAvailability() throws {
        let status = status()
        guard status.isAvailable else {
            throw LLMError.api(status.message)
        }
    }
}
