import Foundation
import XCTest
@testable import MBoardCore

final class WAVEncoderTests: XCTestCase {
    func testEncodesValid16kHzRIFFWaveHeaderAndSamples() throws {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.0, -1.0]
        let wav = try WAVEncoder.encodePCM16Mono16kHz(samples: samples, sampleRate: 16_000)

        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        XCTAssertEqual(String(data: wav[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav[12..<16], encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav[36..<40], encoding: .ascii), "data")

        let channels = wav.withUnsafeBytes { ptr in
            ptr.load(fromByteOffset: 22, as: UInt16.self).littleEndian
        }
        let sampleRate = wav.withUnsafeBytes { ptr in
            ptr.load(fromByteOffset: 24, as: UInt32.self).littleEndian
        }
        let bits = wav.withUnsafeBytes { ptr in
            ptr.load(fromByteOffset: 34, as: UInt16.self).littleEndian
        }
        let dataBytes = wav.withUnsafeBytes { ptr in
            ptr.load(fromByteOffset: 40, as: UInt32.self).littleEndian
        }

        XCTAssertEqual(channels, 1)
        XCTAssertEqual(sampleRate, 16_000)
        XCTAssertEqual(bits, 16)
        XCTAssertEqual(dataBytes, UInt32(samples.count * 2))
    }

    func testResamples48kHzTo16kHz() throws {
        // 0.5 seconds at 48 kHz = 24,000 samples -> ~8,000 samples at 16 kHz
        let input = (0..<24_000).map { i in
            sinf(2 * .pi * 440 * Float(i) / 48_000) * 0.25
        }
        let wav = try WAVEncoder.encodePCM16Mono16kHz(samples: input, sampleRate: 48_000)
        let dataBytes = wav.withUnsafeBytes { ptr in
            ptr.load(fromByteOffset: 40, as: UInt32.self).littleEndian
        }
        let outFrames = Int(dataBytes) / 2
        XCTAssertEqual(outFrames, 8_000, accuracy: 256)
    }

    func testThrowsOnEmptyOrInvalidRate() {
        XCTAssertThrowsError(try WAVEncoder.encodePCM16Mono16kHz(samples: [], sampleRate: 16_000)) { error in
            XCTAssertEqual(error as? AudioEncodingError, .emptyAudio)
        }
        XCTAssertThrowsError(try WAVEncoder.encodePCM16Mono16kHz(samples: [0.1], sampleRate: 0)) { error in
            XCTAssertEqual(error as? AudioEncodingError, .invalidSampleRate(0))
        }
    }
}
