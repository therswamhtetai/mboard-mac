import AVFoundation
import CoreAudio
import Foundation

public enum MicrophonePermissionStatus: Equatable, Sendable {
    case authorized
    case notDetermined
    case deniedOrRestricted
}

public enum AudioCaptureError: LocalizedError, Equatable, Sendable {
    case permissionDenied
    case alreadyInUse
    case invalidInputFormat
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone permission is required for dictation."
        case .alreadyInUse:
            return "Microphone is already in use by another capture session."
        case .invalidInputFormat:
            return "Could not read microphone audio format."
        case .engineStartFailed(let reason):
            return "Could not start microphone: \(reason)"
        }
    }
}

public struct CaptureSessionHandle: Equatable, Hashable, Sendable {
    public let id: UUID
    public init(id: UUID = UUID()) {
        self.id = id
    }
}

public struct CaptureStartResult: Sendable {
    public let handle: CaptureSessionHandle
    public let capture: SpeechCapture
    public let deviceFallbackNotice: String?
    public let isBluetoothInput: Bool

    public init(
        handle: CaptureSessionHandle,
        capture: SpeechCapture,
        deviceFallbackNotice: String? = nil,
        isBluetoothInput: Bool = false
    ) {
        self.handle = handle
        self.capture = capture
        self.deviceFallbackNotice = deviceFallbackNotice
        self.isBluetoothInput = isBluetoothInput
    }
}

public protocol AudioCapturing: Sendable {
    func permissionStatus() -> MicrophonePermissionStatus
    func requestPermission() async -> Bool
    func availableInputDevices() -> [AudioInputDevice]
    func startCapture(
        preferredDeviceID: String?,
        onMaxDuration: (@Sendable () -> Void)?,
        onConfigurationInterrupted: (@Sendable () -> Void)?
    ) throws -> CaptureStartResult
    func stopCapture(handle: CaptureSessionHandle) -> CapturedUtterance?
    func cancelCapture(handle: CaptureSessionHandle)
}

public final class AudioCaptureService: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var activeHandle: CaptureSessionHandle?
    private var engine: AVAudioEngine?
    private var activeCapture: SpeechCapture?
    private var configObserver: NSObjectProtocol?

    public init() {}

    public func permissionStatus() -> MicrophonePermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .deniedOrRestricted
        @unknown default:
            return .deniedOrRestricted
        }
    }

    public func requestPermission() async -> Bool {
        switch permissionStatus() {
        case .authorized:
            return true
        case .deniedOrRestricted:
            return false
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        }
    }

    public func availableInputDevices() -> [AudioInputDevice] {
        CoreAudioDeviceDirectory.inputDevices()
    }

    public func startCapture(
        preferredDeviceID: String?,
        onMaxDuration: (@Sendable () -> Void)? = nil,
        onConfigurationInterrupted: (@Sendable () -> Void)? = nil
    ) throws -> CaptureStartResult {
        guard permissionStatus() == .authorized else {
            throw AudioCaptureError.permissionDenied
        }

        lock.lock()
        if activeHandle != nil {
            lock.unlock()
            throw AudioCaptureError.alreadyInUse
        }
        let handle = CaptureSessionHandle()
        activeHandle = handle
        lock.unlock()

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        var fallbackNotice: String?

        if let preferredDeviceID, !preferredDeviceID.isEmpty {
            if let deviceID = CoreAudioDeviceDirectory.deviceID(forUID: preferredDeviceID) {
                do {
                    try CoreAudioDeviceDirectory.setInputDevice(deviceID, on: inputNode)
                    let applied = CoreAudioDeviceDirectory.currentInputDeviceID(on: inputNode)
                    if applied != deviceID {
                        fallbackNotice = "Preferred microphone unavailable; using system default."
                    }
                } catch {
                    fallbackNotice = "Could not select preferred microphone; using system default."
                }
            } else {
                fallbackNotice = "Selected microphone disconnected; using system default."
            }
        }

        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            lock.lock()
            if activeHandle == handle { activeHandle = nil }
            lock.unlock()
            throw AudioCaptureError.invalidInputFormat
        }

        let capture = SpeechCapture(rate: format.sampleRate)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            if capture.append(buffer) {
                onMaxDuration?()
            }
        }

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let stillActive = (self.activeHandle == handle)
            self.lock.unlock()
            if stillActive {
                onConfigurationInterrupted?()
            }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            inputNode.removeTap(onBus: 0)
            lock.lock()
            if activeHandle == handle { activeHandle = nil }
            lock.unlock()
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }

        lock.lock()
        self.engine = audioEngine
        self.activeCapture = capture
        self.configObserver = observer
        lock.unlock()
        let activeDeviceID = CoreAudioDeviceDirectory.currentInputDeviceID(on: inputNode)
            ?? CoreAudioDeviceDirectory.defaultInputDeviceID()
        let isBluetoothInput = CoreAudioDeviceDirectory.isBluetoothInputDevice(activeDeviceID)
        return CaptureStartResult(
            handle: handle,
            capture: capture,
            deviceFallbackNotice: fallbackNotice,
            isBluetoothInput: isBluetoothInput
        )
    }

    public func stopCapture(handle: CaptureSessionHandle) -> CapturedUtterance? {
        lock.lock()
        guard activeHandle == handle else {
            lock.unlock()
            return nil
        }
        let currentEngine = engine
        let capture = activeCapture
        let obs = configObserver
        activeHandle = nil
        engine = nil
        activeCapture = nil
        configObserver = nil
        lock.unlock()

        if let obs { NotificationCenter.default.removeObserver(obs) }
        if let currentEngine {
            currentEngine.inputNode.removeTap(onBus: 0)
            currentEngine.stop()
        }
        return capture?.finish()
    }

    public func cancelCapture(handle: CaptureSessionHandle) {
        lock.lock()
        guard activeHandle == handle else {
            lock.unlock()
            return
        }
        let currentEngine = engine
        let capture = activeCapture
        let obs = configObserver
        activeHandle = nil
        engine = nil
        activeCapture = nil
        configObserver = nil
        lock.unlock()

        if let obs { NotificationCenter.default.removeObserver(obs) }
        if let currentEngine {
            currentEngine.inputNode.removeTap(onBus: 0)
            currentEngine.stop()
        }
        capture?.cancel()
    }
}

private enum CoreAudioDeviceDirectory {
    static func inputDevices() -> [AudioInputDevice] {
        let defaultID = defaultInputDeviceID()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0
        else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }

        var devices: [AudioInputDevice] = []
        for id in deviceIDs where hasInputChannels(deviceID: id) {
            guard let uid = stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID: id, selector: kAudioObjectPropertyName)
            else {
                continue
            }
            devices.append(AudioInputDevice(id: uid, name: name, isDefault: id == defaultID))
        }
        return devices
    }

    static func deviceID(forUID targetUID: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0
        else {
            return nil
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return nil
        }
        for id in deviceIDs where hasInputChannels(deviceID: id) {
            if stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) == targetUID {
                return id
            }
        }
        return nil
    }

    static func setInputDevice(_ deviceID: AudioDeviceID, on inputNode: AVAudioInputNode) throws {
        var id = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard let audioUnit = inputNode.audioUnit else { return }
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            size
        )
        if status != noErr {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func currentInputDeviceID(on inputNode: AVAudioInputNode) -> AudioDeviceID? {
        guard let audioUnit = inputNode.audioUnit else { return nil }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            &size
        )
        return status == noErr ? id : nil
    }

    static func defaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    static func isBluetoothInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0, deviceID != AudioDeviceID(kAudioObjectUnknown) else {
            return false
        }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport)
        guard status == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size
        else {
            return false
        }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return false
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.contains { $0.mNumberChannels > 0 }
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let retained = cfStr
        else {
            return nil
        }
        return retained.takeRetainedValue() as String
    }
}
