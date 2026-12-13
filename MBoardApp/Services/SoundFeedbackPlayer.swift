import AppKit
import AVFoundation
import CoreAudio
import Foundation
import MBoardCore

private final class BundleToken {}

private final class SerialCueEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.mboard.sound-cues", qos: .userInteractive)
    private let lock = NSLock()
    private let startData: Data?
    private let stopData: Data?
    private var currentPlayer: AVAudioPlayer?
    private var requestGeneration: UInt64 = 0

    init(startData: Data?, stopData: Data?) {
        self.startData = startData
        self.stopData = stopData
    }

    func enqueueStart(suppressForBluetoothInput: Bool? = nil) {
        guard let data = startData else { return }
        enqueue(data: data, volume: 0.72, bluetoothOverride: suppressForBluetoothInput)
    }

    func enqueueStop() {
        guard let data = stopData else { return }
        enqueue(data: data, volume: 0.68, bluetoothOverride: false)
    }

    private func enqueue(data: Data, volume: Float, bluetoothOverride: Bool?) {
        lock.lock()
        requestGeneration &+= 1
        let gen = requestGeneration
        lock.unlock()

        queue.async { [weak self] in
            guard let self, self.isCurrentGeneration(gen) else { return }
            let shouldSkip: Bool
            switch bluetoothOverride {
            case .some(true):
                shouldSkip = true
            case .some(false):
                shouldSkip = false
            case .none:
                shouldSkip = Self.isDefaultInputBluetooth()
            }
            if shouldSkip {
                return
            }
            self.currentPlayer?.stop()
            self.currentPlayer = nil
            do {
                let player = try AVAudioPlayer(data: data)
                player.volume = volume
                player.prepareToPlay()
                if self.isCurrentGeneration(gen) {
                    player.play()
                    self.currentPlayer = player
                }
            } catch {
                // Non-fatal: feedback cues are optional UX polish.
            }
        }
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return gen == requestGeneration
    }

    private static func isDefaultInputBluetooth() -> Bool {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devStatus = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard devStatus == noErr, deviceID != kAudioObjectUnknown else { return false }

        var transport: UInt32 = 0
        var transportSize = UInt32(MemoryLayout<UInt32>.size)
        var transportAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let transStatus = AudioObjectGetPropertyData(
            deviceID,
            &transportAddr,
            0,
            nil,
            &transportSize,
            &transport
        )
        guard transStatus == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

public final class SoundFeedbackPlayer: SoundPlaying, @unchecked Sendable {
    private let engine: SerialCueEngine

    public init() {
        let bundle = Self.resourceBundle()
        let startURL = bundle.url(forResource: "cue_start", withExtension: "wav")
        let stopURL = bundle.url(forResource: "cue_stop", withExtension: "wav")
        let startData = startURL.flatMap { try? Data(contentsOf: $0) }
        let stopData = stopURL.flatMap { try? Data(contentsOf: $0) }
        self.engine = SerialCueEngine(startData: startData, stopData: stopData)
    }

    @MainActor public func playStart() {
        engine.enqueueStart(suppressForBluetoothInput: nil)
    }

    @MainActor public func playStart(suppressForBluetoothInput: Bool) {
        engine.enqueueStart(suppressForBluetoothInput: suppressForBluetoothInput)
    }

    @MainActor public func playStop() {
        engine.enqueueStop()
    }

    @MainActor public func playSuccess() {
        // Quiet after successful dictation/paste; only Start and Stop cues play.
    }

    @MainActor public func playError() {
        // Quiet on error/noSpeech; recovery is visual without jarring system beeps.
    }

    public static func resourceBundle() -> Bundle {
        if Bundle.main.url(forResource: "cue_start", withExtension: "wav") != nil {
            return Bundle.main
        }
        return Bundle(for: BundleToken.self)
    }
}
