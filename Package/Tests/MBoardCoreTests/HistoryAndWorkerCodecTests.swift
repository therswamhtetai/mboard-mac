import Foundation
import XCTest
@testable import MBoardCore

final class HistoryAndWorkerCodecTests: XCTestCase {
    func testHistoryStorePersistsAndRespectsMaxLimit() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-history-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("history.json")
        let store = HistoryStore(fileURL: fileURL, maxRecords: 2)

        for idx in 1...3 {
            await store.append(
                DictationRecord(
                    createdAt: Date(timeIntervalSince1970: TimeInterval(idx * 100)),
                    rawText: "raw \(idx)",
                    enhancedText: "clean \(idx)",
                    durationSeconds: 2.0,
                    speechEngine: .naraSAR,
                    enhancerModel: "google/gemini-2.5-flash-lite",
                    pasteOutcome: .pasted(appName: "Notes"),
                    targetAppName: "Notes"
                )
            )
        }

        let reloaded = HistoryStore(fileURL: fileURL, maxRecords: 2)
        let records = await reloaded.allRecords()
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.map(\.enhancedText), ["clean 3", "clean 2"])
    }

    func testWorkerCodecEncodesNewlineDelimitedJSONAndDecodesResponse() throws {
        let data = try WorkerCodec.encodeRequest(["id": "req-1", "cmd": "ping"])
        XCTAssertEqual(data.last, 0x0A)

        let respJSON = #"{"id":"req-1","ok":true,"engine":"nara","text":"Hello မင်္ဂလာပါ","direction":"my2en","infer_ms":340.5,"rss_mb":512.0}"#
        let decoded = try WorkerCodec.decodeResponse(from: respJSON)
        XCTAssertEqual(decoded.id, "req-1")
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.engine, "nara")
        XCTAssertEqual(decoded.text, "Hello မင်္ဂလာပါ")
        XCTAssertEqual(decoded.direction, "my2en")
        XCTAssertEqual(decoded.infer_ms, 340.5)

        let translateReq = try WorkerCodec.encodeRequest([
            "id": "tr-1",
            "cmd": "translate",
            "engine": "myanmar_translator",
            "text": "မင်္ဂလာပါ",
            "direction": "my2en",
            "num_beams": 2,
        ])
        XCTAssertEqual(translateReq.last, 0x0A)
        let reqObj = try JSONSerialization.jsonObject(with: translateReq) as? [String: Any]
        XCTAssertEqual(reqObj?["cmd"] as? String, "translate")
        XCTAssertEqual(reqObj?["direction"] as? String, "my2en")
    }

    func testHotKeyBindingFormatsDisplayTokensAndDetectsConflicts() {
        let def = HotKeyBinding.defaultBinding
        XCTAssertEqual(def.displayTokens, ["⌥", "Space"])
        XCTAssertNil(def.potentialSystemConflict)

        let spotlight = HotKeyBinding(keyCode: 49, carbonModifiers: 256, keyLabel: "Space")
        XCTAssertNotNil(spotlight.potentialSystemConflict)
    }

    func testLocalASRWorkerClientSurvivesPreviewCancellationAndPrioritizesFinal() async throws {
        let pythonPath = ["/opt/homebrew/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        let pythonURL = try XCTUnwrap(pythonPath.map { URL(fileURLWithPath: $0) })

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-worker-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pidMarker = dir.appendingPathComponent("worker.pid")
        let scriptURL = dir.appendingPathComponent("mock_worker.py")
        let script = """
        import json, os, sys, time
        with open(\(String(reflecting: pidMarker.path)), "a") as f:
            f.write(str(os.getpid()) + "\\n")
        for line in sys.stdin:
            req = json.loads(line)
            cmd = req.get("cmd")
            if cmd == "warmup":
                print(json.dumps({"id": req["id"], "ok": True, "loaded": True}), flush=True)
            elif cmd == "transcribe":
                time.sleep(0.18)
                print(json.dumps({"id": req["id"], "ok": True, "text": "ok-" + str(os.getpid()), "infer_ms": 180.0}), flush=True)
            elif cmd == "shutdown":
                print(json.dumps({"id": req["id"], "ok": True}), flush=True)
                sys.exit(0)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let client = LocalASRWorkerClient(
            paths: WorkerPaths(pythonURL: pythonURL, workerScriptURL: scriptURL, modelsRootURL: dir, freococoVocabURL: nil),
            idleTimeoutSeconds: 60
        )

        _ = try await client.warmup(engine: "nara")
        let previewTask = Task {
            try await client.transcribe(engine: "nara", wavData: Data("RIFF".utf8), isPreview: true, timeoutSeconds: 10)
        }
        try await Task.sleep(for: .milliseconds(40))
        previewTask.cancel()

        // Final transcription immediately after cancelling an in-flight preview must succeed on the SAME worker PID.
        let finalResp = try await client.transcribe(engine: "nara", wavData: Data("RIFF".utf8), isPreview: false, timeoutSeconds: 10)
        XCTAssertTrue(finalResp.ok)
        XCTAssertTrue((finalResp.text ?? "").hasPrefix("ok-"))

        let pidLines = try String(contentsOf: pidMarker, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(pidLines.count, 1, "Worker should NOT have restarted when preview cancelled")

        await client.shutdown()
    }

    func testCancelledFinalRequestReapsStalledWorkerAndCleansUpTempWAV() async throws {
        let pythonPath = ["/opt/homebrew/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        let pythonURL = try XCTUnwrap(pythonPath.map { URL(fileURLWithPath: $0) })

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-worker-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let seenWAVPathFile = dir.appendingPathComponent("wav_path.txt")
        let scriptURL = dir.appendingPathComponent("slow_worker.py")
        let script = """
        import json, sys, time
        for line in sys.stdin:
            req = json.loads(line)
            if req.get("cmd") == "transcribe":
                with open(\(String(reflecting: seenWAVPathFile.path)), "w") as f:
                    f.write(req["wav_path"])
                time.sleep(2.5)
                print(json.dumps({"id": req["id"], "ok": True, "text": "late"}), flush=True)
            elif req.get("cmd") == "shutdown":
                print(json.dumps({"id": req["id"], "ok": True}), flush=True)
                sys.exit(0)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let client = LocalASRWorkerClient(
            paths: WorkerPaths(pythonURL: pythonURL, workerScriptURL: scriptURL, modelsRootURL: dir, freococoVocabURL: nil),
            idleTimeoutSeconds: 60
        )

        let finalTask = Task {
            try await client.transcribe(engine: "nara", wavData: Data("RIFFslow".utf8), isPreview: false, timeoutSeconds: 10)
        }
        try await Task.sleep(for: .milliseconds(150))
        finalTask.cancel()
        _ = await finalTask.result

        // Temp WAV written by the cancelled task must be removed once the worker finishes/reaps.
        if let path = try? String(contentsOf: seenWAVPathFile, encoding: .utf8) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path), "Orphan WAV file left behind: \(path)")
        }

        let stopped = await client.unload()
        XCTAssertTrue(stopped)
    }

    func testWorkerEOFAfterFlushedReplyAndQueuedWAVSurviveShutdown() async throws {
        let pythonPath = ["/opt/homebrew/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        let pythonURL = try XCTUnwrap(pythonPath.map { URL(fileURLWithPath: $0) })

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mboard-worker-eof-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("flush_exit_worker.py")
        let script = """
        import json, os, sys, time
        for line in sys.stdin:
            req = json.loads(line)
            cmd = req.get("cmd")
            if cmd == "warmup":
                time.sleep(0.08)
                print(json.dumps({"id": req["id"], "ok": True, "loaded": True}), flush=True)
            elif cmd == "transcribe":
                exists = os.path.isfile(req["wav_path"])
                print(json.dumps({"id": req["id"], "ok": exists, "text": "flushed-ok" if exists else "missing-wav"}), flush=True)
                sys.exit(0)
            elif cmd == "shutdown":
                print(json.dumps({"id": req["id"], "ok": True}), flush=True)
                sys.exit(0)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let client = LocalASRWorkerClient(
            paths: WorkerPaths(pythonURL: pythonURL, workerScriptURL: scriptURL, modelsRootURL: dir, freococoVocabURL: nil),
            idleTimeoutSeconds: 60
        )

        // Start warmup, queue shutdown ahead of transcribe, then transcribe:
        // shutdown must NOT delete queued transcribe's WAV, and transcribe's immediate stdout+exit(0) must be read cleanly.
        let warmupTask = Task { try await client.warmup(engine: "nara") }
        try await Task.sleep(for: .milliseconds(25))
        let shutdownTask = Task { await client.shutdown() }
        try await Task.sleep(for: .milliseconds(10))
        let transcribeTask = Task {
            try await client.transcribe(engine: "nara", wavData: Data("RIFFok".utf8), isPreview: false, timeoutSeconds: 10)
        }
        _ = try await warmupTask.value
        await shutdownTask.value

        let resp = try await transcribeTask.value
        XCTAssertTrue(resp.ok)
        XCTAssertEqual(resp.text, "flushed-ok")
        await client.shutdown()
    }
}
