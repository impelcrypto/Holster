import Foundation

/// Providers the GUI can create on demand, without hand-editing config.yaml.
public enum ProviderPreset {
    public static let openCodeGo = "opencode-go"
    public static let openCodeGoBaseURL = "https://opencode.ai/zen/go/v1"
    public static let gemini = "gemini"
    public static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/openai"
    public static let bionic = "bionic"
    public static let bionicBaseURL = "http://127.0.0.1:1234/v1"
    public static let apple = "apple"
    public static let appleBaseURL = "apple://on-device"
    public static let appleModel = "system"
    public static let custom = "custom"

    public static func normalizedModelID(_ model: String, providerName: String) -> String {
        guard providerName == gemini, model.hasPrefix("models/") else { return model }
        return String(model.dropFirst("models/".count))
    }
}

extension CommandConfig {
    /// GPT-5.x and Bionic models think when the field is absent, so nil becomes "none".
    /// OpenCode Go models cannot stop thinking, so nil and "none" become "low".
    // ponytail: name-prefix heuristics; per-model table if the model zoo grows
    public func resolvedReasoning(providerName: String, model: String) -> String? {
        if providerName == ProviderPreset.apple { return nil }
        if providerName == ProviderPreset.openCodeGo, reasoning == nil || reasoning == "none" {
            return "low"
        }
        if let reasoning { return reasoning }
        return providerName == ProviderPreset.bionic || model.hasPrefix("gpt-5") ? "none" : nil
    }
}

/// GUI edits write back to the same files the user can edit by hand.
/// Note: YAML comments do not survive a GUI save (the file is re-serialized).
extension ConfigStore {
    public struct CommandDraft: Equatable {
        public var name: String
        public var hotkey: String
        public var provider: String
        public var model: String
        /// "" = provider default; otherwise "none" / "low" / "medium" / "high".
        public var reasoning: String
        /// Only written for the opencode-go / bionic / custom presets.
        public var baseURL: String
        public var apiKey: String
        public var copyOnSelect: Bool
        public var promptFile: String
        public var promptText: String
        /// "" = no fallback; the model only applies when a provider is set.
        public var fallbackProvider: String
        public var fallbackModel: String
        /// Bionic preload and prompt cache; on unless turned off.
        public var cache: Bool

        public init(
            name: String = "",
            hotkey: String = "",
            provider: String = "",
            model: String = "",
            reasoning: String = "",
            baseURL: String = "",
            apiKey: String = "",
            copyOnSelect: Bool = false,
            promptFile: String = "",
            promptText: String = "",
            fallbackProvider: String = "",
            fallbackModel: String = "",
            cache: Bool = true
        ) {
            self.name = name
            self.hotkey = hotkey
            self.provider = provider
            self.model = model
            self.reasoning = reasoning
            self.baseURL = baseURL
            self.apiKey = apiKey
            self.copyOnSelect = copyOnSelect
            self.promptFile = promptFile
            self.promptText = promptText
            self.fallbackProvider = fallbackProvider
            self.fallbackModel = fallbackModel
            self.cache = cache
        }
    }

    public func draft(for command: CommandConfig) -> CommandDraft {
        let providerName = command.provider ?? config?.defaultProvider ?? ""
        let provider = config?.providers[providerName]
        return CommandDraft(
            name: command.name,
            hotkey: command.hotkey ?? "",
            provider: providerName,
            model: command.model,
            reasoning: command.reasoning ?? "",
            baseURL: provider?.baseURL ?? "",
            apiKey: "",
            copyOnSelect: command.wantsCopyOnSelect,
            promptFile: command.prompt,
            promptText: (try? promptText(for: command)) ?? "",
            fallbackProvider: command.fallbackProvider ?? "",
            fallbackModel: command.fallbackModel ?? "",
            cache: command.wantsCache)
    }

    /// Saves a draft as command `originalName` (nil = new command), writing
    /// both config.yaml and the prompt file.
    public func saveCommand(originalName: String?, draft: CommandDraft) throws {
        guard var config else {
            throw ConfigError.validation("Fix config.yaml before editing commands in the GUI")
        }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            throw ConfigError.validation("Command name cannot be empty")
        }
        guard !draft.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ConfigError.validation("Model cannot be empty")
        }

        let apiKey = draft.apiKey.isEmpty
            ? config.providers[draft.provider]?.apiKey
            : draft.apiKey

        switch draft.provider {
        case ProviderPreset.openCodeGo:
            // ponytail: preset always re-asserts the canonical URL; hand-edits lose.
            config.providers[ProviderPreset.openCodeGo] = ProviderConfig(
                baseURL: ProviderPreset.openCodeGoBaseURL,
                apiKey: apiKey)
        case ProviderPreset.gemini:
            config.providers[ProviderPreset.gemini] = ProviderConfig(
                baseURL: ProviderPreset.geminiBaseURL,
                apiKey: apiKey)
        case ProviderPreset.bionic, ProviderPreset.custom:
            let baseURL = draft.baseURL.trimmingCharacters(in: .whitespaces)
            guard !baseURL.isEmpty else {
                throw ConfigError.validation("Provider \"\(draft.provider)\" needs a base URL")
            }
            config.providers[draft.provider] = ProviderConfig(
                baseURL: baseURL,
                apiKey: apiKey)
        case ProviderPreset.apple:
            config.providers[ProviderPreset.apple] = ProviderConfig(
                baseURL: ProviderPreset.appleBaseURL,
                apiKey: nil)
        default:
            break
        }

        let promptFile = draft.promptFile.isEmpty ? slugify(name) + ".md" : draft.promptFile
        let hasFallback = !draft.fallbackProvider.isEmpty
        let command = CommandConfig(
            name: name,
            hotkey: draft.hotkey.isEmpty ? nil : draft.hotkey,
            prompt: promptFile,
            provider: draft.provider.isEmpty ? nil : draft.provider,
            model: ProviderPreset.normalizedModelID(
                draft.model.trimmingCharacters(in: .whitespaces),
                providerName: draft.provider),
            reasoning: draft.provider == ProviderPreset.apple || draft.reasoning.isEmpty
                ? nil : draft.reasoning,
            copyOnSelect: draft.copyOnSelect ? true : nil,
            fallbackProvider: hasFallback ? draft.fallbackProvider : nil,
            fallbackModel: hasFallback && !draft.fallbackModel.isEmpty
                ? ProviderPreset.normalizedModelID(
                    draft.fallbackModel, providerName: draft.fallbackProvider)
                : nil,
            cache: draft.provider == ProviderPreset.bionic && !draft.cache ? false : nil)

        if let originalName, let index = config.commands.firstIndex(where: { $0.name == originalName }) {
            config.commands[index] = command
        } else {
            config.commands.append(command)
        }
        try config.validate()

        try FileManager.default.createDirectory(
            at: promptsDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let promptURL = try resolvePromptURL(promptFile)
        try draft.promptText.write(to: promptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: promptURL.path)
        try write(config)
    }

    /// Persists the Speak voice picked in Settings. A nil provider leaves the
    /// existing base_url/provider setup alone, so a voice pick can't clobber it.
    public func saveTTS(provider: String? = nil, voice: String) throws {
        guard var config else {
            throw ConfigError.validation("Fix config.yaml before editing settings in the GUI")
        }
        var tts = config.tts ?? TTSConfig(provider: "edge")
        if let provider { tts.provider = provider }
        tts.voice = voice
        config.tts = tts
        try write(config)
    }

    public func deleteCommand(named name: String) throws {
        guard var config else { return }
        config.commands.removeAll { $0.name == name }
        try write(config)
        // The prompt file stays on disk on purpose; deleting text a user may
        // want back is worse than leaving a stray file.
    }

    private func slugify(_ name: String) -> String {
        let lowered = name.lowercased()
        let mapped = lowered.map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        return String(mapped).split(separator: "-").joined(separator: "-")
    }
}
