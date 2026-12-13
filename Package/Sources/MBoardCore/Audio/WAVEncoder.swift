import AVFoundation
import Foundation

public enum AudioEncodingError: LocalizedError, Equatable, Sendable {
    case emptyAudio
    case invalidSampleRate(Double)
    case converterCreationFailed
    case conversionFailed

    public var errorDescription: String? {
        switch self {
        case .emptyAudio:
            return "No audio samples captured."
        case .invalidSampleRate(let rate):
            return "Unsupported audio sample rate: \(rate)"
        case .converterCreationFailed:
            return "Could not initialize audio resampler."
        case .conversionFailed:
            return "Could not convert audio to 16 kHz PCM."
        }
    }
}

public struct CapturedUtterance: Sendable {
    public let monoSamples: [Float]
    public let sampleRate: Double
    public let hasSpeech: Bool

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(monoSamples.count) / sampleRate
    }

    public init(monoSamples: [Float], sampleRate: Double, hasSpeech: Bool) {
        self.monoSamples = monoSamples
        self.sampleRate = sampleRate
        self.hasSpeech = hasSpeech
    }
}

public enum WAVEncoder {
    public static let targetSampleRate: Double = 16_000

    /// Converts mono Float32 samples at `sampleRate` into 16 kHz mono PCM16 RIFF WAV bytes.
    public static func encodePCM16Mono16kHz(samples: [Float], sampleRate: Double) throws -> Data {
        guard !samples.isEmpty else {
            throw AudioEncodingError.emptyAudio
        }
        guard sampleRate.isFinite, sampleRate > 0 else {
            throw AudioEncodingError.invalidSampleRate(sampleRate)
        }

        let resampled: [Float]
        if abs(sampleRate - targetSampleRate) < 1.0 {
            resampled = samples
        } else {
            resampled = try resampleTo16kHz(samples: samples, fromSampleRate: sampleRate)
        }

        return buildRIFFWave(pcmFloatSamples: resampled, sampleRate: Int(targetSampleRate))
    }

    private static func resampleTo16kHz(samples: [Float], fromSampleRate: Double) throws -> [Float] {
        guard let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: fromSampleRate, channels: 1),
              let targetFormat = AVAudioFormat(standardFormatWithSampleRate: targetSampleRate, channels: 1),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat),
              let inputBuffer = AVAudioPCMBuffer(
                  pcmFormat: sourceFormat,
                  frameCapacity: AVAudioFrameCount(samples.count)
              )
        else {
            throw AudioEncodingError.converterCreationFailed
        }

        let estimatedFrames = Int(ceil(Double(samples.count) * (targetSampleRate / fromSampleRate))) + 512
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: AVAudioFrameCount(max(estimatedFrames, 256))
        ) else {
            throw AudioEncodingError.converterCreationFailed
        }

        inputBuffer.frameLength = inputBuffer.frameCapacity
        if let channel = inputBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                channel.update(from: base, count: ptr.count)
            }
        }

        final class InputState: @unchecked Sendable {
            var supplied = false
        }
        let state = InputState()
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if state.supplied {
                outStatus.pointee = .endOfStream
                return nil
            }
            state.supplied = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0,
              let outChannel = outputBuffer.floatChannelData?[0]
        else {
            throw AudioEncodingError.conversionFailed
        }

        return Array(UnsafeBufferPointer(start: outChannel, count: Int(outputBuffer.frameLength)))
    }

    public static func buildRIFFWave(pcmFloatSamples: [Float], sampleRate: Int) -> Data {
        let numSamples = pcmFloatSamples.count
        let dataByteCount = numSamples * 2
        let riffChunkSize = UInt32(36 + dataByteCount)

        var data = Data(capacity: 44 + dataByteCount)
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendUInt32LE(&data, riffChunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"

        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendUInt32LE(&data, 16)                          // Subchunk1Size (PCM)
        appendUInt16LE(&data, 1)                           // AudioFormat (1 = PCM)
        appendUInt16LE(&data, 1)                           // NumChannels (1 = mono)
        appendUInt32LE(&data, UInt32(sampleRate))          // SampleRate
        appendUInt32LE(&data, UInt32(sampleRate * 2))      // ByteRate
        appendUInt16LE(&data, 2)                           // BlockAlign
        appendUInt16LE(&data, 16)                          // BitsPerSample

        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendUInt32LE(&data, UInt32(dataByteCount))

        var pcm16 = [Int16](repeating: 0, count: numSamples)
        for i in 0..<numSamples {
            let clamped = max(-1.0 as Float, min(1.0 as Float, pcmFloatSamples[i]))
            let scaled = clamped * 32767.0
            pcm16[i] = Int16(scaled.rounded())
        }
        pcm16.withUnsafeBytes { raw in
            data.append(contentsOf: raw)
        }
        return data
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
