import Foundation
import XCTest
@testable import MBoardCore

final class SpeechCaptureTests: XCTestCase {
    func testSilenceReturnsNilOnFinish() {
        let capture = SpeechCapture(rate: 16_000)
        capture.appendMonoSamples([Float](repeating: 0.0005, count: 16_000))
        XCTAssertFalse(capture.hasSpeech)
        XCTAssertNil(capture.finish())
    }

    func testSupportsLongRecordingsOver20Seconds() {
        let capture = SpeechCapture(rate: 16_000)
        let chunk = (0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.2 }
        for _ in 0..<25 {
            let ended = capture.appendMonoSamples(chunk)
            XCTAssertFalse(ended)
        }
        XCTAssertTrue(capture.hasSpeech)
        let finished = capture.finish()
        XCTAssertNotNil(finished)
        XCTAssertEqual(finished?.durationSeconds ?? 0, 25.0, accuracy: 0.01)
    }

    func testWaveformAttackAndDecayAndQuietSettle() {
        let capture = SpeechCapture(rate: 16_000)
        let loud = (0..<1600).map { i in sinf(Float(i) * 0.1) * 0.4 }
        capture.appendMonoSamples(loud)

        let t0: TimeInterval = 100.0
        let barsLoud = capture.takeBarLevels(now: t0)
        XCTAssertEqual(barsLoud.count, SpeechCapture.barCount)
        let centerIdx = SpeechCapture.barCount / 2
        XCTAssertGreaterThan(barsLoud[centerIdx], 0.15)

        var barsQuiet = barsLoud
        for step in 1...40 {
            barsQuiet = capture.takeBarLevels(now: t0 + Double(step) * 0.05)
        }
        XCTAssertLessThan(barsQuiet[centerIdx], 0.02)
    }

    func testContiguousPreviewCommitsAtPauseAndSegmentsLongSpeechWithoutDroppingAudio() {
        let capture = SpeechCapture(rate: 16_000)
        let speech = (0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.25 }
        let silence = [Float](repeating: 0.0, count: 16_000) // 1.0s silence > 0.85s threshold

        capture.appendMonoSamples(speech)
        let activeWindow = capture.nextPreviewWindow()
        XCTAssertNotNil(activeWindow)
        XCTAssertEqual(activeWindow?.startIndex, 0)
        XCTAssertFalse(activeWindow?.isPauseBoundary ?? true)
        capture.markPreviewSucceeded(endIndex: activeWindow!.endIndex, wasPauseBoundary: false)

        capture.appendMonoSamples(silence)
        let pauseWindow = capture.nextPreviewWindow()
        XCTAssertNotNil(pauseWindow)
        XCTAssertEqual(pauseWindow?.startIndex, 0)
        XCTAssertTrue(pauseWindow?.isPauseBoundary ?? false)
        capture.markPreviewSucceeded(endIndex: pauseWindow!.endIndex, wasPauseBoundary: true)

        // Append more speech and confirm the next window starts contiguously from the previous commit end!
        capture.appendMonoSamples(speech)
        let nextWindow = capture.nextPreviewWindow()
        XCTAssertNotNil(nextWindow)
        XCTAssertEqual(nextWindow?.startIndex, pauseWindow?.endIndex)
    }

    func testBoundaryFailureOrEmptyDefersWithoutSkippingSpeech() {
        let capture = SpeechCapture(rate: 16_000)
        let speech = (0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.25 }
        let silence = [Float](repeating: 0.0, count: 16_000)
        capture.appendMonoSamples(speech)
        capture.appendMonoSamples(silence)

        let pauseWindow = capture.nextPreviewWindow()
        XCTAssertEqual(pauseWindow?.startIndex, 0)
        XCTAssertTrue(pauseWindow?.isPauseBoundary ?? false)

        // Two boundary failures must defer the pause boundary WITHOUT advancing committedStartIndex!
        capture.markPreviewFailed(endIndex: pauseWindow!.endIndex, wasPauseBoundary: true)
        capture.markPreviewFailed(endIndex: pauseWindow!.endIndex, wasPauseBoundary: true)

        capture.appendMonoSamples(speech)
        let afterRetry = capture.nextPreviewWindow()
        XCTAssertNotNil(afterRetry)
        XCTAssertEqual(afterRetry?.startIndex, 0, "Committed index must stay at 0 so prior audio is preserved")
    }

    func testMaxWindowBoundaryFailuresAdvancePastStuckSegmentWithoutLooping() {
        let capture = SpeechCapture(rate: 16_000)
        // 17 seconds of continuous speech > 15s maxWindowSeconds
        let longSpeech = (0..<(16_000 * 17)).map { i in sinf(Float(i) * 0.1) * 0.25 }
        capture.appendMonoSamples(longSpeech)

        let first = capture.nextPreviewWindow(maxWindowSeconds: 15.0)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.startIndex, 0)
        XCTAssertTrue(first?.isPauseBoundary ?? false)

        // Failing twice when buffer already reached maxWindowSeconds must advance committedStartIndex past the stuck slice
        capture.markPreviewFailed(endIndex: first!.endIndex, wasPauseBoundary: true, wasMaxWindowSplit: first!.isMaxWindowSplit)
        capture.markPreviewFailed(endIndex: first!.endIndex, wasPauseBoundary: true, wasMaxWindowSplit: first!.isMaxWindowSplit)

        capture.appendMonoSamples((0..<16_000).map { i in sinf(Float(i) * 0.1) * 0.25 })
        let next = capture.nextPreviewWindow(maxWindowSeconds: 15.0)
        XCTAssertNotNil(next)
        XCTAssertEqual(next?.startIndex, first?.endIndex, "Max-window failure must advance preview past stuck segment")
    }

    func testShortPauseCrossing15sWhileInFlightDoesNotSkipShortPauseAudio() {
        let capture = SpeechCapture(rate: 16_000)
        let speech = (0..<(16_000 * 3)).map { i in sinf(Float(i) * 0.1) * 0.25 }
        let silence = [Float](repeating: 0.0, count: 16_000)
        capture.appendMonoSamples(speech)
        capture.appendMonoSamples(silence)

        let shortPause = capture.nextPreviewWindow(maxWindowSeconds: 15.0)
        XCTAssertNotNil(shortPause)
        XCTAssertEqual(shortPause?.startIndex, 0)
        XCTAssertFalse(shortPause?.isMaxWindowSplit ?? true)

        // While preview ASR for shortPause is in flight, user speaks past the 15s max window!
        let tailSpeech = (0..<(16_000 * 13)).map { i in sinf(Float(i) * 0.1) * 0.25 }
        capture.appendMonoSamples(tailSpeech)

        capture.markPreviewFailed(endIndex: shortPause!.endIndex, wasPauseBoundary: true, wasMaxWindowSplit: shortPause!.isMaxWindowSplit)
        capture.markPreviewFailed(endIndex: shortPause!.endIndex, wasPauseBoundary: true, wasMaxWindowSplit: shortPause!.isMaxWindowSplit)

        let afterFail = capture.nextPreviewWindow(maxWindowSeconds: 15.0)
        XCTAssertNotNil(afterFail)
        XCTAssertEqual(afterFail?.startIndex, 0, "Failing a short pause even after buffer reaches 15s must NOT skip the short pause audio")
    }
}
