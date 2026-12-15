import Foundation
import XCTest
@testable import MBoardCore

private final class MockHFURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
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

final class CustomModelInspectorTests: XCTestCase {
    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockHFURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    func testParseHuggingFaceRepoIDStripsURLsQueriesAndSubpaths() {
        XCTAssertEqual(
            CustomModelInspector.parseHuggingFaceRepoID("https://huggingface.co/freococo/MyanmarTranslator-210M-Pro"),
            "freococo/MyanmarTranslator-210M-Pro"
        )
        XCTAssertEqual(
            CustomModelInspector.parseHuggingFaceRepoID("https://huggingface.co/freococo/MyanmarTranslator-210M-Pro/tree/main?tab=files#readme"),
            "freococo/MyanmarTranslator-210M-Pro"
        )
        XCTAssertEqual(
            CustomModelInspector.parseHuggingFaceRepoID("https://hf.co/aungzaythant/Raj-0.6B/"),
            "aungzaythant/Raj-0.6B"
        )
        XCTAssertEqual(
            CustomModelInspector.parseHuggingFaceRepoID("mlx-community/Qwen3-ASR-0.6B-8bit"),
            "mlx-community/Qwen3-ASR-0.6B-8bit"
        )
        XCTAssertNil(CustomModelInspector.parseHuggingFaceRepoID("https://huggingface.co/datasets/foo/bar"))
        XCTAssertNil(CustomModelInspector.parseHuggingFaceRepoID("https://example.com/owner/repo"))
        XCTAssertNil(CustomModelInspector.parseHuggingFaceRepoID("invalid-only-one-part"))
        XCTAssertNil(CustomModelInspector.parseHuggingFaceRepoID("../bad"))
    }

    func testMatchBuiltInReposCaseInsensitive() {
        XCTAssertEqual(
            CustomModelInspector.matchBuiltInRepo("freococo/MyanmarTranslator-210M-Pro"),
            .builtInTranslator
        )
        XCTAssertEqual(
            CustomModelInspector.matchBuiltInRepo("YeeNyunn/nara-sar"),
            .builtInSpeech(.naraSAR)
        )
        XCTAssertEqual(
            CustomModelInspector.matchBuiltInRepo("aungzaythant/raj-0.6b"),
            .builtInSpeech(.rajLocalMLX)
        )
        XCTAssertEqual(
            CustomModelInspector.matchBuiltInRepo("thura2/freococo-myanmar-asr-onnx"),
            .builtInSpeech(.freococoBurmeseOnly)
        )
        XCTAssertNil(CustomModelInspector.matchBuiltInRepo("mlx-community/Qwen3-ASR-0.6B-8bit"))
    }

    func testInspectHuggingFaceDetectsMyanmarTranslatorAndFiltersCheckpoints() async throws {
        let session = makeMockSession()
        MockHFURLProtocol.handler = { req in
            let urlStr = req.url?.absoluteString ?? ""
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if urlStr.contains("/tree/") {
                let tree = """
                [
                  {"type":"file","path":"model.safetensors","size":421812880},
                  {"type":"file","path":"tokenizer.model","size":2210735},
                  {"type":"file","path":"config.json","size":857},
                  {"type":"file","path":"generation_config.json","size":195},
                  {"type":"file","path":"checkpoint-step-25000/model.safetensors","size":421812880},
                  {"type":"file","path":"checkpoint-step-25000/training_state.pt","size":999999999}
                ]
                """
                return (resp, Data(tree.utf8))
            }
            let meta = """
            {
              "id": "freococo/MyanmarTranslator-210M-Pro",
              "author": "freococo",
              "sha": "a54829110fb5e663fadd427c13270fde8636060c",
              "pipeline_tag": "translation",
              "tags": ["myanmartranslator", "license:apache-2.0"],
              "config": {
                "architectures": ["MyanmarTranslatorForConditionalGeneration"],
                "model_type": "myanmartranslator"
              },
              "cardData": { "license": "apache-2.0" }
            }
            """
            return (resp, Data(meta.utf8))
        }

        let res = try await CustomModelInspector.inspectHuggingFaceRepo(
            "https://huggingface.co/freococo/MyanmarTranslator-210M-Pro",
            session: session
        )
        XCTAssertEqual(res.repoID, "freococo/MyanmarTranslator-210M-Pro")
        XCTAssertEqual(res.builtInMatch, .builtInTranslator)
        XCTAssertEqual(res.license, "apache-2.0")
        XCTAssertEqual(res.compatibility, .compatible(format: .myanmarTranslatorMLX, role: .translation, subdir: nil))
        XCTAssertEqual(res.estimatedBytes, 421_812_880 + 2_210_735 + 857 + 195)
    }

    func testInspectHuggingFaceDetectsSubdirMLXAndRejectsPyTorchBinOnly() async throws {
        let session = makeMockSession()
        MockHFURLProtocol.handler = { req in
            let urlStr = req.url?.absoluteString ?? ""
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if urlStr.contains("/api/models/custom/asr-mlx/tree/") {
                let tree = """
                [
                  {"type":"file","path":"mlx/model.safetensors","size":900000000},
                  {"type":"file","path":"mlx/config.json","size":512},
                  {"type":"file","path":"mlx/vocab.json","size":1024}
                ]
                """
                return (resp, Data(tree.utf8))
            }
            if urlStr.contains("/resolve/") && urlStr.hasSuffix("mlx/config.json") {
                return (resp, Data(#"{"model_type":"qwen3_asr"}"#.utf8))
            }
            if urlStr.contains("/api/models/custom/asr-mlx") {
                return (resp, Data(#"{"id":"custom/asr-mlx","author":"custom","sha":"abc123","tags":["mlx"]}"#.utf8))
            }
            if urlStr.contains("/tree/") {
                let ptTree = """
                [
                  {"type":"file","path":"pytorch_model.bin","size":500000000},
                  {"type":"file","path":"config.json","size":400}
                ]
                """
                return (resp, Data(ptTree.utf8))
            }
            return (resp, Data(#"{"id":"other/pt-only","author":"other","sha":"def456","config":{"model_type":"whisper"}}"#.utf8))
        }

        let mlxRes = try await CustomModelInspector.inspectHuggingFaceRepo("custom/asr-mlx", session: session)
        XCTAssertEqual(mlxRes.compatibility, .compatible(format: .mlxQwen3ASR, role: .speech, subdir: "mlx"))
        XCTAssertNil(mlxRes.builtInMatch)

        let ptRes = try await CustomModelInspector.inspectHuggingFaceRepo("other/pt-only", session: session)
        if case .unsupported(let reason) = ptRes.compatibility {
            XCTAssertTrue(reason.contains("PyTorch"))
        } else {
            XCTFail("Expected PyTorch-only repo to be rejected")
        }
    }

    func testInspectLocalDirectoryDetectsAllSupportedFormats() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mboard-inspect-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        // 1. MyanmarTranslator MLX
        let trDir = root.appendingPathComponent("translator", isDirectory: true)
        try fm.createDirectory(at: trDir, withIntermediateDirectories: true)
        try Data(#"{"model_type":"myanmartranslator"}"#.utf8).write(to: trDir.appendingPathComponent("config.json"))
        try Data([1, 2, 3]).write(to: trDir.appendingPathComponent("model.safetensors"))
        try Data([4, 5, 6]).write(to: trDir.appendingPathComponent("tokenizer.model"))
        XCTAssertEqual(
            CustomModelInspector.inspectLocalDirectory(trDir).compatibility,
            .compatible(format: .myanmarTranslatorMLX, role: .translation, subdir: nil)
        )

        // 2. Nara SAR
        let naraDir = root.appendingPathComponent("nara", isDirectory: true)
        try fm.createDirectory(at: naraDir.appendingPathComponent("onnx"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: naraDir.appendingPathComponent("sar.json"))
        try Data("lm".utf8).write(to: naraDir.appendingPathComponent("language.lm"))
        try Data("onnx".utf8).write(to: naraDir.appendingPathComponent("onnx/acoustic.onnx"))
        XCTAssertEqual(
            CustomModelInspector.inspectLocalDirectory(naraDir).compatibility,
            .compatible(format: .naraSAR, role: .speech, subdir: nil)
        )

        // 3. Qwen3-ASR MLX
        let qwenDir = root.appendingPathComponent("qwen", isDirectory: true)
        try fm.createDirectory(at: qwenDir, withIntermediateDirectories: true)
        try Data(#"{"model_type":"qwen3_asr"}"#.utf8).write(to: qwenDir.appendingPathComponent("config.json"))
        try Data([1]).write(to: qwenDir.appendingPathComponent("model.safetensors"))
        try Data("{}".utf8).write(to: qwenDir.appendingPathComponent("vocab.json"))
        XCTAssertEqual(
            CustomModelInspector.inspectLocalDirectory(qwenDir).compatibility,
            .compatible(format: .mlxQwen3ASR, role: .speech, subdir: nil)
        )

        // 4. CTC ONNX
        let onnxDir = root.appendingPathComponent("ctc", isDirectory: true)
        try fm.createDirectory(at: onnxDir, withIntermediateDirectories: true)
        try Data([1, 2]).write(to: onnxDir.appendingPathComponent("burmese_ctc.onnx"))
        XCTAssertEqual(
            CustomModelInspector.inspectLocalDirectory(onnxDir).compatibility,
            .compatible(format: .ctcONNX, role: .speech, subdir: nil)
        )
    }
}
