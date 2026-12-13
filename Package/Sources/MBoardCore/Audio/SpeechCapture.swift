import Accelerate
import AVFoundation
import Foundation

public struct PreviewWindow: Sendable {
    public let utterance: CapturedUtterance
    public let startIndex: Int
    public let endIndex: Int
    public let isPauseBoundary: Bool
    public let isMaxWindowSplit: Bool

    public init(
        utterance: CapturedUtterance,
        startIndex: Int,
        endIndex: Int,
        isPauseBoundary: Bool,
        isMaxWindowSplit: Bool = false
    ) {
        self.utterance = utterance
        self.startIndex = startIndex
        self.endIndex = endIndex
        self.isPauseBoundary = isPauseBoundary
        self.isMaxWindowSplit = isMaxWindowSplit
    }
}

/// Real-time audio buffer & VAD tracker.
/// Audio callbacks append samples under NSLock; display & recognition read snapshots off-thread.
public final class SpeechCapture: @unchecked Sendable {
    public static let barCount = 9
    public static let defaultMaxDurationSeconds: Double = 300.0
    public static let defaultVoiceThreshold: Float = 0.006

    private let lock = NSLock()
    public let rate: Double
    private let maxSamples: Int
    private let voiceThreshold: Float

    private var samples: [Float] = []
    private var voicedFrames: Int = 0
    private var lastVoiceSampleIndex: Int = 0
    private var lastPreviewVoiceSampleIndex: Int = 0
    private var committedStartIndex: Int = 0
    private var detectedPauseEndIndex: Int = 0
    private var consecutiveFailuresAtBoundary: Int = 0
    private var lastMaxWindowSamples: Int
    private var ended: Bool = false

    private var meterPeak: Float = 0
    private var inputChannel: Int = 0

    // Smoothed 9-bar waveform state (60 ms attack, 200 ms release)
    private var barLevels: [Float] = Array(repeating: 0, count: barCount)
    private var lastBarUpdateTime: TimeInterval?

    public init(
        rate: Double,
        maxDurationSeconds: Double = SpeechCapture.defaultMaxDurationSeconds,
        voiceThreshold: Float = SpeechCapture.defaultVoiceThreshold
    ) {
        self.rate = max(1, rate)
        self.maxSamples = max(1, Int(self.rate * maxDurationSeconds))
        self.voiceThreshold = voiceThreshold
        self.lastMaxWindowSamples = max(Int(self.rate), Int(self.rate * 15.0))
        self.samples.reserveCapacity(Int(min(self.rate * 30, Double(self.maxSamples))))
    }

    public var hasSpeech: Bool {
        lock.lock()
        defer { lock.unlock() }
        return Double(voicedFrames) >= rate * 0.12
    }

    public var currentDurationSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(samples.count) / rate
    }

    /// Appends an AVAudioPCMBuffer from the audio tap. Returns true once when max duration is reached.
    @discardableResult
    public func append(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channels = buffer.floatChannelData else { return false }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return false }

        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return false }

        let remaining = maxSamples - samples.count
        let length = min(frameCount, remaining)
        guard length > 0 else {
            ended = true
            return true
        }

        let stride = max(1, buffer.stride)

        func rmsLevel(of channel: Int) -> Float {
            var rms: Float = 0
            vDSP_rmsqv(channels[channel], vDSP_Stride(stride), &rms, vDSP_Length(length))
            return rms
        }

        if inputChannel >= channelCount { inputChannel = 0 }
        var rms = rmsLevel(of: inputChannel)
        if channelCount > 1 && rms <= voiceThreshold {
            let current = inputChannel
            for candidateChannel in 0..<channelCount where candidateChannel != current {
                let candidate = rmsLevel(of: candidateChannel)
                if candidate > rms {
                    inputChannel = candidateChannel
                    rms = candidate
                }
            }
        }

        let input = channels[inputChannel]
        if stride == 1 {
            samples.append(contentsOf: UnsafeBufferPointer(start: input, count: length))
        } else {
            for idx in 0..<length {
                samples.append(input[idx * stride])
            }
        }

        recordVoiceMetricsLocked(rms: rms, appendedCount: length)

        if samples.count >= maxSamples {
            ended = true
            return true
        }
        return false
    }

    /// Appends raw mono Float32 samples (useful for deterministic unit tests).
    @discardableResult
    public func appendMonoSamples(_ mono: [Float]) -> Bool {
        guard !mono.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return false }

        let length = min(mono.count, maxSamples - samples.count)
        guard length > 0 else {
            ended = true
            return true
        }

        var rms: Float = 0
        mono.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(length))
        }

        samples.append(contentsOf: mono.prefix(length))
        recordVoiceMetricsLocked(rms: rms, appendedCount: length)

        if samples.count >= maxSamples {
            ended = true
            return true
        }
        return false
    }

    private func recordVoiceMetricsLocked(rms: Float, appendedCount: Int) {
        meterPeak = max(meterPeak, rms)
        if rms > voiceThreshold {
            voicedFrames += appendedCount
            lastVoiceSampleIndex = samples.count
        } else {
            let quiet = samples.count - lastVoiceSampleIndex
            if lastVoiceSampleIndex > committedStartIndex,
               Double(quiet) >= rate * 0.85,
               detectedPauseEndIndex <= lastVoiceSampleIndex {
                detectedPauseEndIndex = samples.count
            }
        }
    }

    /// Reads instant dB-normalized level [0, 1] and resets peak between display frames.
    public func takeMeterLevel() -> Float {
        lock.lock()
        let peak = meterPeak
        meterPeak = 0
        lock.unlock()
        return Self.normalizedMeterLevel(fromRMS: peak)
    }

    /// Updates and returns 9 smoothed waveform bar heights [0, 1] with 60ms attack & 200ms release.
    public func takeBarLevels(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [Float] {
        lock.lock()
        let peak = meterPeak
        meterPeak = 0
        let prevTime = lastBarUpdateTime ?? (now - (1.0 / 60.0))
        lastBarUpdateTime = now
        let dt = Float(max(0.001, min(0.25, now - prevTime)))
        let level = Self.normalizedMeterLevel(fromRMS: peak)

        let centerIndex = Float(Self.barCount - 1) / 2.0
        for idx in 0..<Self.barCount {
            let distance = abs(Float(idx) - centerIndex) / max(1, centerIndex)
            let profile = 1.0 - (0.58 * distance * distance)
            let modulation = level > 0.02
                ? (0.86 + 0.14 * sinf(Float(now) * 14.0 + Float(idx) * 1.15))
                : 1.0
            let target = min(1.0, max(0.0, level * profile * modulation))
            let tau: Float = target >= barLevels[idx] ? 0.060 : 0.200
            let alpha = 1.0 - expf(-dt / tau)
            barLevels[idx] = barLevels[idx] + alpha * (target - barLevels[idx])
        }
        let snapshot = barLevels
        lock.unlock()
        return snapshot
    }

    /// Returns the next contiguous uncommitted preview window starting strictly at `committedStartIndex`.
    /// Never advances `committedStartIndex` or `lastPreviewVoiceSampleIndex` until `markPreviewSucceeded` is called.
    public func nextPreviewWindow(maxWindowSeconds: Double = 15.0) -> PreviewWindow? {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { return nil }
        guard Double(voicedFrames) >= rate * 0.12 else { return nil }

        let total = samples.count
        let maxWindowSamples = max(Int(rate), Int(rate * maxWindowSeconds))
        lastMaxWindowSamples = maxWindowSamples

        // 1. If a pause boundary was captured after committedStartIndex, commit the contiguous segment up to that pause.
        if detectedPauseEndIndex > committedStartIndex && consecutiveFailuresAtBoundary < 2 {
            let endIdx = min(detectedPauseEndIndex, committedStartIndex + maxWindowSamples)
            if endIdx > committedStartIndex, Double(endIdx - committedStartIndex) >= rate * 0.40 {
                let slice = Array(samples[committedStartIndex..<endIdx])
                return PreviewWindow(
                    utterance: CapturedUtterance(monoSamples: slice, sampleRate: rate, hasSpeech: true),
                    startIndex: committedStartIndex,
                    endIndex: endIdx,
                    isPauseBoundary: true,
                    isMaxWindowSplit: false
                )
            }
        }

        // 2. If continuous uninterrupted speech exceeds maxWindowSeconds, segment cleanly at the quietest window near the tail.
        let uncommittedLength = total - committedStartIndex
        if uncommittedLength >= maxWindowSamples && consecutiveFailuresAtBoundary < 2 {
            let splitEnd = findQuietestSplitLocked(
                from: committedStartIndex + Int(Double(maxWindowSamples) * 0.72),
                to: committedStartIndex + maxWindowSamples
            )
            let slice = Array(samples[committedStartIndex..<splitEnd])
            return PreviewWindow(
                utterance: CapturedUtterance(monoSamples: slice, sampleRate: rate, hasSpeech: true),
                startIndex: committedStartIndex,
                endIndex: splitEnd,
                isPauseBoundary: true,
                isMaxWindowSplit: true
            )
        }

        // 3. Otherwise emit live interim tail from committedStartIndex..<total when new voice arrived.
        guard Double(uncommittedLength) >= rate * 0.65,
              lastVoiceSampleIndex > lastPreviewVoiceSampleIndex
        else {
            return nil
        }

        let endIdx = min(total, committedStartIndex + maxWindowSamples)
        let slice = Array(samples[committedStartIndex..<endIdx])
        return PreviewWindow(
            utterance: CapturedUtterance(monoSamples: slice, sampleRate: rate, hasSpeech: true),
            startIndex: committedStartIndex,
            endIndex: endIdx,
            isPauseBoundary: false
        )
    }

    public func markPreviewSucceeded(endIndex: Int, wasPauseBoundary: Bool) {
        lock.lock()
        defer { lock.unlock() }
        consecutiveFailuresAtBoundary = 0
        let clamped = max(committedStartIndex, min(endIndex, samples.count))
        if wasPauseBoundary {
            committedStartIndex = clamped
            lastPreviewVoiceSampleIndex = max(lastPreviewVoiceSampleIndex, min(lastVoiceSampleIndex, clamped))
            if detectedPauseEndIndex <= clamped {
                detectedPauseEndIndex = 0
            }
        } else {
            lastPreviewVoiceSampleIndex = max(lastPreviewVoiceSampleIndex, min(lastVoiceSampleIndex, clamped))
        }
    }

    public func markPreviewBoundaryDeferred(endIndex: Int, wasMaxWindowSplit: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        detectedPauseEndIndex = 0
        consecutiveFailuresAtBoundary = 0
        if wasMaxWindowSplit {
            advanceIfStuckAtMaxWindowLocked(endIndex: endIndex)
        }
    }

    public func markPreviewFailed(endIndex: Int, wasPauseBoundary: Bool, wasMaxWindowSplit: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        if wasPauseBoundary {
            consecutiveFailuresAtBoundary += 1
            if consecutiveFailuresAtBoundary >= 2 {
                detectedPauseEndIndex = 0
                consecutiveFailuresAtBoundary = 0
                if wasMaxWindowSplit {
                    advanceIfStuckAtMaxWindowLocked(endIndex: endIndex)
                }
            }
        } else {
            lastPreviewVoiceSampleIndex = max(lastPreviewVoiceSampleIndex, min(lastVoiceSampleIndex, endIndex))
        }
    }

    private func advanceIfStuckAtMaxWindowLocked(endIndex: Int) {
        if samples.count - committedStartIndex >= lastMaxWindowSamples {
            let nextCommit = max(committedStartIndex, min(endIndex, samples.count))
            committedStartIndex = nextCommit
            lastPreviewVoiceSampleIndex = max(lastPreviewVoiceSampleIndex, min(lastVoiceSampleIndex, nextCommit))
        }
    }

    private func findQuietestSplitLocked(from searchStart: Int, to searchEnd: Int) -> Int {
        let low = max(committedStartIndex + Int(rate), searchStart)
        let high = min(samples.count, searchEnd)
        guard high - low > 3200 else { return high }

        var bestEnd = high
        var quietest = Double.infinity
        let windowLen = 1600 // 100 ms at 16 kHz (or scaled briefly; relative energy still finds silence)
        var idx = low
        while idx + windowLen <= high {
            var rms: Float = 0
            samples.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                vDSP_rmsqv(base + idx, 1, &rms, vDSP_Length(windowLen))
            }
            let energy = Double(rms)
            if energy < quietest {
                quietest = energy
                bestEnd = idx + windowLen / 2
            }
            idx += 320
        }
        return bestEnd
    }

    /// Stops recording and returns the complete captured utterance, or nil if no speech was detected.
    public func finish() -> CapturedUtterance? {
        lock.lock()
        defer { lock.unlock() }
        ended = true
        let spoke = Double(voicedFrames) >= rate * 0.12
        guard spoke, !samples.isEmpty else {
            samples.removeAll()
            return nil
        }
        let copy = samples
        return CapturedUtterance(monoSamples: copy, sampleRate: rate, hasSpeech: true)
    }

    public func cancel() {
        lock.lock()
        ended = true
        samples.removeAll()
        meterPeak = 0
        lock.unlock()
    }

    public static func normalizedMeterLevel(fromRMS rms: Float) -> Float {
        guard rms > 0.0001 else { return 0 }
        let db = 20.0 * log10f(rms)
        return min(1.0, max(0.0, (db + 56.0) / 44.0))
    }
}
