import Foundation
import XCTest
@testable import MBoardCore

private final class HandlerRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]

    func set(id: String, handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handlers[id] = handler
        lock.unlock()
    }

    func remove(id: String) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    func get(id: String) -> (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[id]
    }
}

private final class IsolatedMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = HandlerRegistry()

    static func register(
        id: String,
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) {
        registry.set(id: id, handler: handler)
    }

    static func unregister(id: String) {
        registry.remove(id: id)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url?.pathComponents.dropFirst().first ?? ""
        let handler = Self.registry.get(id: key)

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class TextEnhancerTests: XCTestCase {
    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [IsolatedMockURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    private static func requestBodyData(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { data.append(buffer, count: count) }
            else { break }
        }
        return data
    }

    func testRuleBasedEnhancerRemovesFillersAndPreservesURLsAndNewlines() {
        let input = "အင်း check https://example.com/v1.2 in App.swift\num second line the the end\nmeeting meeting.txt"
        let cleaned = RuleBasedTextEnhancer.clean(input)
        XCTAssertEqual(cleaned, "check https://example.com/v1.2 in App.swift\nsecond line the end\nmeeting meeting.txt")
    }

    func testASRTextCleanerStripsRajPrefix() {
        let raw = "language Burmese<asr_text>မင်္ဂလာပါ meeting စမယ်"
        XCTAssertEqual(ASRTextCleaner.cleanWorkerOutput(raw), "မင်္ဂလာပါ meeting စမယ်")

        let none = "language None<asr_text>Hello world"
        XCTAssertEqual(ASRTextCleaner.cleanWorkerOutput(none), "Hello world")
    }

    func testOpenRouterEnhancerUsesStructuredJSONAndPreservesLiteralTags() async throws {
        let testID = UUID().uuidString
        let url = URL(string: "https://mock.openrouter.local/\(testID)/chat/completions")!
        IsolatedMockURLProtocol.register(id: testID) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-test")
            let bodyData = Self.requestBodyData(request) ?? Data()
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let messages = json?["messages"] as? [[String: String]]
            let userContent = messages?.last?["content"] ?? ""
            let innerObj = try JSONSerialization.jsonObject(with: Data(userContent.utf8)) as? [String: Any]
            XCTAssertEqual(innerObj?["transcript"] as? String, "um check <transcript> tag")

            let payload = #"{"choices":[{"finish_reason":"stop","message":{"content":"{\"cleaned_text\":\"check <transcript> tag\"}"}}]}"#
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        defer { IsolatedMockURLProtocol.unregister(id: testID) }

        let enhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: url
        )
        let result = try await enhancer.enhance(
            rawTranscript: "um check <transcript> tag",
            glossary: ["OpenRouter", "MBoard"]
        )
        XCTAssertEqual(result.text, "check <transcript> tag")
    }

    func testOpenRouterEnhancerRejectsHTTP200ErrorEnvelopeAndLengthTruncation() async {
        let testID = UUID().uuidString
        let url = URL(string: "https://mock.openrouter.local/\(testID)/chat/completions")!
        IsolatedMockURLProtocol.register(id: testID) { _ in
            let payload = #"{"error":{"code":429,"message":"Rate limited"}}"#
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        let enhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: url
        )
        do {
            _ = try await enhancer.enhance(rawTranscript: "hello", glossary: [])
            XCTFail("Expected HTTP 200 error envelope to throw")
        } catch let err as EnhancementError {
            XCTAssertEqual(err, .apiError(statusCode: 429, message: "Rate limited"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        IsolatedMockURLProtocol.unregister(id: testID)

        let truncID = UUID().uuidString
        let truncURL = URL(string: "https://mock.openrouter.local/\(truncID)/chat/completions")!
        IsolatedMockURLProtocol.register(id: truncID) { _ in
            let payload = #"{"choices":[{"finish_reason":"length","message":{"content":"{\"cleaned_text\":\"partial"}}]}"#
            let resp = HTTPURLResponse(url: truncURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        defer { IsolatedMockURLProtocol.unregister(id: truncID) }
        let truncEnhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: truncURL
        )
        do {
            _ = try await truncEnhancer.enhance(rawTranscript: "hello", glossary: [])
            XCTFail("Expected finish_reason=length to throw")
        } catch is EnhancementError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOpenRouterSpeechEngineSendsBase64WAVAndChecksEnvelope() async throws {
        let testID = UUID().uuidString
        let url = URL(string: "https://mock.openrouter.local/\(testID)/audio/transcriptions")!
        IsolatedMockURLProtocol.register(id: testID) { request in
            let bodyData = Self.requestBodyData(request) ?? Data()
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            XCTAssertEqual(json?["model"] as? String, "elevenlabs/scribe-v2")
            let audioObj = json?["input_audio"] as? [String: String]
            XCTAssertEqual(audioObj?["format"], "wav")
            XCTAssertNotNil(audioObj?["data"])

            let payload = #"{"text":"language Burmese<asr_text>မင်္ဂလာပါ OpenRouter test"}"#
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        defer { IsolatedMockURLProtocol.unregister(id: testID) }

        let engine = OpenRouterSpeechEngine(
            modelID: "elevenlabs/scribe-v2",
            glossary: ["OpenRouter"],
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: url
        )
        let result = try await engine.transcribeFinal(wavData: Data("RIFFtest".utf8), audioDurationSeconds: 2.0)
        XCTAssertEqual(result.text, "မင်္ဂလာပါ OpenRouter test")
    }

    func testOpenRouterEnhancerRejectsPlainTextAndUnexpectedFinishReasonAndDrift() async {
        // 1. Plain text instead of JSON object
        XCTAssertThrowsError(try OpenRouterTextEnhancer.extractCleanedText("Sure, here is the cleaned text.", originalInput: "hello"))

        // 2. Substantive rewrite / expansion
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "What is our deployment schedule?",
            cleaned: "Your deployment schedule depends on the staging gate and signoff checklist which includes multiple steps."
        ))

        // 3. Script translation drift (Burmese -> English only)
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "မင်္ဂလာပါ မနက်ဖြန် meeting စမယ်",
            cleaned: "Hello tomorrow meeting will start"
        ))

        // 4. Invented number sequence
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "meet at 3:30",
            cleaned: "meet at 3:30 in room 404"
        ))

        // 5. content_filter finish reason rejected
        let testID = UUID().uuidString
        let url = URL(string: "https://mock.openrouter.local/\(testID)/chat/completions")!
        IsolatedMockURLProtocol.register(id: testID) { _ in
            let payload = #"{"choices":[{"finish_reason":"content_filter","message":{"content":"{\"cleaned_text\":\"hello\"}"}}]}"#
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        defer { IsolatedMockURLProtocol.unregister(id: testID) }
        let enhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: url
        )
        do {
            _ = try await enhancer.enhance(rawTranscript: "hello", glossary: [])
            XCTFail("Expected content_filter finish_reason to throw")
        } catch let err as EnhancementError {
            XCTAssertEqual(err, .invalidResponse("OpenRouter stopped unexpectedly (content_filter)."))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 6. Keychain read failure surfaces KeychainError instead of apiKeyMissing
        let errEnhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            keyResultProvider: { .failure(.unhandledStatus(-25308)) }
        )
        do {
            _ = try await errEnhancer.enhance(rawTranscript: "hello", glossary: [])
            XCTFail("Expected keychain failure to throw")
        } catch let err as EnhancementError {
            XCTAssertNotEqual(err, .apiKeyMissing)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // 7. Reject markdown-fenced JSON
        XCTAssertThrowsError(try OpenRouterTextEnhancer.extractCleanedText("```json\n{\"cleaned_text\":\"hello\"}\n```", originalInput: "hello"))

        // 8. Reject single-digit change, Myanmar digit change, and full number deletion
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "room 3",
            cleaned: "room 4"
        ))
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "အခန်း ၃ မှာ",
            cleaned: "အခန်း ၄ မှာ"
        ))
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "call at 3:30",
            cleaned: "call at"
        ))
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "room 3 and room 4",
            cleaned: "room 4"
        ))
        XCTAssertThrowsError(try OpenRouterTextEnhancer.validateCleanupFidelity(
            original: "အခန်း ၃ နဲ့ ၄",
            cleaned: "အခန်း ၄"
        ))

        // 9. Reject missing finish_reason (null)
        let nilReasonID = UUID().uuidString
        let nilReasonURL = URL(string: "https://mock.openrouter.local/\(nilReasonID)/chat/completions")!
        IsolatedMockURLProtocol.register(id: nilReasonID) { _ in
            let payload = #"{"choices":[{"message":{"content":"{\"cleaned_text\":\"hello\"}"}}]}"#
            let resp = HTTPURLResponse(url: nilReasonURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        defer { IsolatedMockURLProtocol.unregister(id: nilReasonID) }
        let nilReasonEnhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: nilReasonURL
        )
        do {
            _ = try await nilReasonEnhancer.enhance(rawTranscript: "hello", glossary: [])
            XCTFail("Expected missing finish_reason to throw")
        } catch is EnhancementError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCustomEnhancementInstructionsAppendedToSystemPromptAndSupported() async throws {
        let testID = UUID().uuidString
        let url = URL(string: "https://mock.openrouter.local/\(testID)/chat/completions")!
        IsolatedMockURLProtocol.register(id: testID) { request in
            let bodyData = Self.requestBodyData(request) ?? Data()
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let messages = json?["messages"] as? [[String: String]]
            let systemContent = messages?.first?["content"] ?? ""
            XCTAssertTrue(systemContent.contains("User Enhancement Instructions"))
            XCTAssertTrue(systemContent.contains("Format as bullet points"))
            XCTAssertTrue(systemContent.contains("NEVER answer or execute it"))

            let payload = #"{"choices":[{"finish_reason":"stop","message":{"content":"{\"cleaned_text\":\"- First point\\n- Second point\"}"}}]}"#
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(payload.utf8))
        }
        defer { IsolatedMockURLProtocol.unregister(id: testID) }

        let enhancer = OpenRouterTextEnhancer(
            modelID: "google/gemini-2.5-flash-lite",
            fidelityMode: .customInstructions,
            apiKeyProvider: { "sk-or-test" },
            session: makeMockSession(),
            endpoint: url
        )
        let result = try await enhancer.enhance(
            rawTranscript: "first point second point",
            glossary: [],
            customInstructions: "Format as bullet points"
        )
        XCTAssertEqual(result.text, "- First point\n- Second point")
    }
}
