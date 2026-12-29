import XCTest
@testable import HolsterKit

final class ConfigTests: XCTestCase {
    /// Only Bionic gets the fixed text as a system message; the other provider
    /// must keep seeing one user message, whichever of the two is the fallback.
    func testOnlyBionicRequestsSplitTheFixedPrompt() throws {
        let config = Config(
            providers: [
                "bionic": ProviderConfig(baseURL: "http://127.0.0.1:1234/v1"),
                "cliproxy": ProviderConfig(baseURL: "http://127.0.0.1:8317/v1"),
            ],
            commands: [])
        func requests(_ primary: String, _ fallback: String, _ template: String) throws
            -> (primary: LLMRequest, fallback: LLMRequest?) {
            try config.makeRequests(
                for: CommandConfig(
                    name: "X", prompt: "x.md", provider: primary, model: "m",
                    fallbackProvider: fallback),
                template: template, selection: "hi", clipboard: "clip")
        }
        let template = "Fix:\n{selection}\n{clipboard}"
        let local = try requests("bionic", "cliproxy", template)
        XCTAssertEqual(local.primary.system, "Fix:\n")
        XCTAssertEqual(local.primary.prompt, "hi\nclip")
        XCTAssertTrue(local.primary.announcesInput)
        XCTAssertNil(local.fallback?.system)
        XCTAssertEqual(local.fallback?.announcesInput, false)
        XCTAssertEqual(local.fallback?.prompt, "Fix:\nhi\nclip")

        let remote = try requests("cliproxy", "bionic", template)
        XCTAssertNil(remote.primary.system)
        XCTAssertEqual(remote.fallback?.system, "Fix:\n")

        // Clipboard text changes per run, so it must not end up in the fixed part.
        XCTAssertEqual(
            try requests("bionic", "cliproxy", "A {clipboard} B {selection}").primary.system, "A ")
        XCTAssertNil(try requests("bionic", "cliproxy", " {selection} fix").primary.system)
        XCTAssertEqual(
            try requests("bionic", "cliproxy", "No placeholder").primary.prompt, "No placeholder")
    }

    func testAppleRequestsSplitPromptIntoInstructions() throws {
        let config = Config(
            providers: [
                ProviderPreset.apple: ProviderConfig(baseURL: ProviderPreset.appleBaseURL),
            ],
            commands: [])
        let command = CommandConfig(
            name: "Grammar", prompt: "grammar.md", provider: ProviderPreset.apple,
            model: ProviderPreset.appleModel, reasoning: "high", cache: false)
        let request = try config.makeRequests(
            for: command, template: "Fix:\n{selection}", selection: "hi", clipboard: nil).primary
        XCTAssertTrue(request.isAppleFoundationModel)
        XCTAssertEqual(request.providerName, ProviderPreset.apple)
        XCTAssertEqual(request.system, "Fix:\n")
        XCTAssertEqual(request.prompt, "hi")
        XCTAssertFalse(request.announcesInput)
        XCTAssertNil(request.reasoningEffort)
    }

    func testAppleRequestsRenderConditionalInstructions() throws {
        let config = Config(
            providers: [
                ProviderPreset.apple: ProviderConfig(baseURL: ProviderPreset.appleBaseURL),
            ],
            commands: [])
        let request = try config.makeRequests(
            for: CommandConfig(
                name: "Translator", prompt: "translator.md", provider: ProviderPreset.apple,
                model: ProviderPreset.appleModel),
            template: "{if language == Japanese}to English{else}to Japanese{/if}\n{selection}",
            selection: "Please review the code.", clipboard: nil).primary
        XCTAssertEqual(request.system, "to Japanese\n")
        XCTAssertEqual(request.prompt, "Please review the code.")
    }

    func testBionicCacheOffKeepsSingleMessage() throws {
        let config = Config(
            providers: [
                ProviderPreset.bionic: ProviderConfig(baseURL: ProviderPreset.bionicBaseURL),
            ],
            commands: [])
        let command = CommandConfig(
            name: "X", prompt: "x.md", provider: ProviderPreset.bionic, model: "m",
            cache: false)
        XCTAssertFalse(command.wantsCache)
        XCTAssertTrue(CommandConfig(name: "Y", prompt: "y.md", model: "m").wantsCache)
        let request = try config.makeRequests(
            for: command, template: "Fix:\n{selection}", selection: "hi", clipboard: nil).primary
        XCTAssertNil(request.system)
        XCTAssertEqual(request.prompt, "Fix:\nhi")
        XCTAssertFalse(request.announcesInput)
    }

    private let validYAML = """
    providers:
      cliproxy:
        base_url: http://127.0.0.1:8317/v1
        api_key: ""
      ollama:
        base_url: http://127.0.0.1:11434/v1
    default_provider: cliproxy
    tts:
      base_url: ""
      model: gpt-4o-mini-tts
      voice: alloy
    commands:
      - name: Grammar Teacher
        hotkey: cmd+shift+g
        prompt: grammar.md
        provider: cliproxy
        model: gpt-5.6-sol
        reasoning: medium
    """

    func testParsesValidConfig() throws {
        let config = try Config.parse(yaml: validYAML)
        XCTAssertEqual(config.providers.count, 2)
        XCTAssertEqual(config.defaultProvider, "cliproxy")
        XCTAssertEqual(config.commands.count, 1)
        let command = config.commands[0]
        XCTAssertEqual(command.name, "Grammar Teacher")
        XCTAssertEqual(command.model, "gpt-5.6-sol")
        XCTAssertEqual(command.reasoning, "medium")
        let resolved = try config.resolveProvider(for: command)
        XCTAssertEqual(resolved.name, "cliproxy")
        XCTAssertEqual(resolved.provider.baseURL, "http://127.0.0.1:8317/v1")
    }

    func testRejectsDuplicateHotkeys() {
        let yaml = """
        providers:
          p:
            base_url: http://localhost:1/v1
        commands:
          - name: A
            hotkey: cmd+shift+g
            prompt: a.md
            model: m
          - name: B
            hotkey: shift+cmd+g
            prompt: b.md
            model: m
        """
        XCTAssertThrowsError(try Config.parse(yaml: yaml)) { error in
            guard case ConfigError.validation(let message) = error else {
                return XCTFail("Expected validation error, got \(error)")
            }
            XCTAssertTrue(message.contains("hotkey"))
        }
    }

    func testInsecureRemoteURLDetection() {
        XCTAssertFalse(isInsecureRemoteURL("http://127.0.0.1:8317/v1"))
        XCTAssertFalse(isInsecureRemoteURL("http://localhost:11434/v1"))
        XCTAssertFalse(isInsecureRemoteURL("https://openrouter.ai/api/v1"))
        XCTAssertTrue(isInsecureRemoteURL("http://192.168.1.20:11434/v1"))
        XCTAssertTrue(isInsecureRemoteURL("http://example.com/v1"))
    }

    func testLegacyKeysAreIgnored() throws {
        let config = try Config.parse(yaml: """
        providers:
          p:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
            model: m
            temperature: 0
            stream: true
        """)
        XCTAssertEqual(config.commands[0].name, "X")
    }

    func testReasoningDefaults() {
        let command = CommandConfig(name: "X", prompt: "x.md", model: "m")
        XCTAssertEqual(command.resolvedReasoning(providerName: "opencode-go", model: "m"), "low")
        XCTAssertNil(command.resolvedReasoning(providerName: "cliproxy", model: "m"))
        XCTAssertEqual(command.resolvedReasoning(providerName: "bionic", model: "m"), "none")
        XCTAssertEqual(
            command.resolvedReasoning(providerName: "cliproxy", model: "gpt-5.6-terra"), "none")
        let explicit = CommandConfig(name: "X", prompt: "x.md", model: "m", reasoning: "high")
        XCTAssertEqual(
            explicit.resolvedReasoning(providerName: "cliproxy", model: "gpt-5.6-terra"), "high")
        XCTAssertNil(explicit.resolvedReasoning(providerName: ProviderPreset.apple, model: "system"))
        XCTAssertEqual(explicit.resolvedReasoning(providerName: "bionic", model: "m"), "high")
        let off = CommandConfig(name: "X", prompt: "x.md", model: "m", reasoning: "none")
        XCTAssertEqual(off.resolvedReasoning(providerName: "bionic", model: "m"), "none")
        XCTAssertEqual(off.resolvedReasoning(providerName: "opencode-go", model: "m"), "low")
    }

    func testGeminiResourceModelNameIsNormalizedWhenConfigLoads() throws {
        let config = try Config.parse(yaml: """
        providers:
          gemini:
            base_url: https://generativelanguage.googleapis.com/v1beta/openai
        commands:
          - name: Gemini
            prompt: gemini.md
            provider: gemini
            model: models/gemini-3.7-flash
        """)

        XCTAssertEqual(config.commands[0].model, "gemini-3.7-flash")
    }

    func testModelsPrefixIsPreservedForOtherProviders() throws {
        let config = try Config.parse(yaml: """
        providers:
          custom:
            base_url: https://example.com/v1
        commands:
          - name: Custom
            prompt: custom.md
            provider: custom
            model: models/custom-model
        """)

        XCTAssertEqual(config.commands[0].model, "models/custom-model")
    }

    func testInvalidReasoningFails() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          p:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
            model: m
            reasoning: extreme
        """))
    }

    func testSingleProviderIsImplicitDefault() throws {
        let config = try Config.parse(yaml: """
        providers:
          only:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
            model: m
        """)
        XCTAssertEqual(try config.resolveProvider(for: config.commands[0]).name, "only")
    }

    func testAmbiguousProviderFails() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
          b:
            base_url: http://localhost:2/v1
        commands:
          - name: X
            prompt: x.md
            model: m
        """))
    }

    func testUnknownProviderReferenceFails() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
            provider: nope
            model: m
        """))
    }

    func testDuplicateCommandNameFails() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
            model: m
          - name: X
            prompt: y.md
            model: m
        """))
    }

    func testInvalidHotkeyFails() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            hotkey: cmd+definitelynotakey
            prompt: x.md
            model: m
        """))
    }

    func testBrokenYAMLReportsError() {
        XCTAssertThrowsError(try Config.parse(yaml: "providers: [broken")) { error in
            XCTAssertTrue(error is ConfigError)
        }
    }

    func testMissingModelReportsPath() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
        """))
    }

    func testUnknownFallbackProviderFails() {
        XCTAssertThrowsError(try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
        commands:
          - name: X
            prompt: x.md
            model: m
            fallback_provider: nope
        """))
    }

    func testResolveFallbackDefaultsToPrimaryModel() throws {
        let config = try Config.parse(yaml: """
        providers:
          a:
            base_url: http://localhost:1/v1
          b:
            base_url: http://localhost:2/v1
        default_provider: a
        commands:
          - name: X
            prompt: x.md
            model: m
            fallback_provider: b
          - name: Y
            prompt: y.md
            model: m
            fallback_provider: b
            fallback_model: m2
          - name: Z
            prompt: z.md
            model: m
        """)
        let x = try XCTUnwrap(config.resolveFallback(for: config.commands[0]))
        XCTAssertEqual(x.name, "b")
        XCTAssertEqual(x.model, "m")
        XCTAssertEqual(config.resolveFallback(for: config.commands[1])?.model, "m2")
        XCTAssertNil(config.resolveFallback(for: config.commands[2]))
    }
}
