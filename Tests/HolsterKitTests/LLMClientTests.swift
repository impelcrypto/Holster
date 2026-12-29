import XCTest
@testable import HolsterKit

final class LLMClientTests: XCTestCase {
    /// A request that fails synchronously, before any content, without network.
    private let broken = LLMRequest(baseURL: "not a url", model: "m", prompt: "p")

    func testFallbackEventEmittedWhenPrimaryFailsBeforeContent() async {
        var events: [LLMEvent] = []
        var thrown: Error?
        do {
            for try await event in LLMClient.streamWithFallback(broken, fallback: broken) {
                events.append(event)
            }
        } catch {
            thrown = error
        }
        // Primary bad URL triggers the fallback, which then fails too.
        XCTAssertEqual(events, [.fallback])
        XCTAssertNotNil(thrown)
    }

    /// Existing endpoints must keep seeing the exact body they saw before, so
    /// the system message appears only when one was asked for.
    func testSystemMessageIsOmittedUnlessSet() throws {
        func messages(_ request: LLMRequest) throws -> [[String: String]] {
            let body = try XCTUnwrap(LLMClient.makeChatRequest(request).httpBody)
            let json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any])
            return try XCTUnwrap(json["messages"] as? [[String: String]])
        }
        let base = LLMRequest(baseURL: "https://example.com/v1", model: "m", prompt: "hello")
        XCTAssertEqual(try messages(base), [["role": "user", "content": "hello"]])

        var withSystem = base
        withSystem.system = "you select line ranges"
        XCTAssertEqual(try messages(withSystem), [
            ["role": "system", "content": "you select line ranges"],
            ["role": "user", "content": "hello"],
        ])

        // The selection must stay last and untouched, after the fixed exchange.
        withSystem.announcesInput = true
        let announced = try messages(withSystem)
        XCTAssertEqual(announced.map { $0["role"] }, ["system", "user", "assistant", "user"])
        XCTAssertEqual(announced.last?["content"], "hello")
    }

    func testTimeoutIsCarriedOntoTheURLRequest() throws {
        let request = LLMRequest(
            baseURL: "https://example.com/v1", model: "m", prompt: "p", timeout: 10)
        XCTAssertEqual(try LLMClient.makeChatRequest(request).timeoutInterval, 10)
        let long = LLMRequest(baseURL: "https://example.com/v1", model: "m", prompt: "p")
        XCTAssertEqual(try LLMClient.makeChatRequest(long).timeoutInterval, 300)
    }

    func testNoFallbackConfiguredPropagatesError() async {
        var events: [LLMEvent] = []
        var thrown: Error?
        do {
            for try await event in LLMClient.streamWithFallback(broken, fallback: nil) {
                events.append(event)
            }
        } catch {
            thrown = error
        }
        XCTAssertEqual(events, [])
        XCTAssertNotNil(thrown)
    }

    func testBionicListsOnlyLibraryLLMs() throws {
        let json = """
        {"models":[
          {"type":"llm","key":"qwen/qwen4-35b-a3b","display_name":"Qwen4"},
          {"type":"embedding","key":"text-embedding-nomic","params_string":null},
          {"type":"llm","key":"google/gemma-4-12b"}
        ]}
        """
        XCTAssertEqual(
            try LLMClient.parseBionicModels(Data(json.utf8)),
            ["google/gemma-4-12b", "qwen/qwen4-35b-a3b"])
    }

    func testBionicNativeURLKeepsHostAndPort() {
        XCTAssertEqual(
            LLMClient.bionicModelsURL("http://127.0.0.1:4321/v1/")?.absoluteString,
            "http://127.0.0.1:4321/api/v1/models")
        XCTAssertNil(LLMClient.bionicModelsURL("http://127.0.0.1:4321/other"))
    }

    func testAppleRequestDetection() {
        XCTAssertTrue(
            LLMRequest(
                baseURL: ProviderPreset.appleBaseURL, model: "system", prompt: "p"
            ).isAppleFoundationModel)
        XCTAssertTrue(
            LLMRequest(
                baseURL: "https://example.com/v1", model: "system",
                providerName: ProviderPreset.apple, prompt: "p"
            ).isAppleFoundationModel)
        XCTAssertFalse(
            LLMRequest(baseURL: "https://example.com/v1", model: "system", prompt: "p")
                .isAppleFoundationModel)
    }

    func testAppleListsOnlySystemModel() async throws {
        let models = try await LLMClient.listModels(
            baseURL: ProviderPreset.appleBaseURL, apiKey: nil,
            providerName: ProviderPreset.apple)
        XCTAssertEqual(models, ["system"])
    }

    func testAppleRejectsNonSystemModel() async {
        let request = LLMRequest(
            baseURL: ProviderPreset.appleBaseURL, model: "pcc", prompt: "p")
        do {
            _ = try await LLMClient.completeOnce(request)
            XCTFail("Expected unsupported model error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("only the on-device model"))
        }
    }

    func testAppleDeltaTracksCumulativeSnapshots() {
        XCTAssertEqual(AppleFoundationModels.delta(previous: "", current: "It"), "It")
        XCTAssertEqual(
            AppleFoundationModels.delta(previous: "It", current: "It *seems*"), " *seems*")
        XCTAssertNil(AppleFoundationModels.delta(previous: "It", current: "It"))
        XCTAssertNil(AppleFoundationModels.delta(previous: "It *seems*", current: "It"))
    }
}
