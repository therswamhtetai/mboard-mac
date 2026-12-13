import AppKit
import Carbon
import Combine
import MBoardCore

@MainActor
public final class HotKeyManager: ObservableObject {
    @Published public private(set) var chordRegistrationError: String?
    @Published public private(set) var inputMonitoringGranted: Bool
    @Published public private(set) var eventTapActive: Bool = false
    @Published public private(set) var singleModifierError: String?
    @Published public private(set) var isEscapeCancelRegistered: Bool = false

    private weak var coordinator: DictationCoordinator?
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var escapeHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var localEscapeMonitor: Any?
    private var activeHotKeyID: UInt32 = 0
    private let escapeHotKeyID: UInt32 = 0x45534301 // Dedicated ID for active-session Escape cancel
    private var activeHotKeyBinding: HotKeyBinding?
    private var nextHotKeyID: UInt32 = 1
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private let hotKeySignature: OSType = 0x4D425244 // 'MBRD'

    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?

    private var isChordHeld = false
    private var chordPressClock: ContinuousClock.Instant?
    private var chordPressTriggerMode: TriggerMode = .toggle
    private var chordMinHoldMs: Int = 150
    private var chordSessionID: UUID?
    private var isRevertingHotKey = false

    private var activeSingleModifier: SingleModifierTrigger = .none
    private var isSingleModHeld = false
    private var singleModPressClock: ContinuousClock.Instant?
    private var singleModPressTriggerMode: TriggerMode = .toggle
    private var singleModMinHoldMs: Int = 150
    private var singleModSessionID: UUID?
    private var singleModInterrupted = false

    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    private var currentSettings = AppSettings()
    private var cancellables = Set<AnyCancellable>()

    private static let rightCommandMask: UInt64 = 0x00000010
    private static let leftCommandMask: UInt64 = 0x00000008
    private static let rightOptionMask: UInt64 = 0x00000040
    private static let leftOptionMask: UInt64 = 0x00000020

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
        self.inputMonitoringGranted = CGPreflightListenEventAccess()
        self.currentSettings = coordinator.settings

        installCarbonHandler()
        observeWorkspaceLifecycle()
        applySettings(coordinator.settings)

        coordinator.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                self?.applySettings(updated)
            }
            .store(in: &cancellables)

        coordinator.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                self?.syncEscapeCancelRegistration(isSessionActive: phase.isSessionActive)
            }
            .store(in: &cancellables)
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let escapeHotKeyRef {
            UnregisterEventHotKey(escapeHotKeyRef)
        }
        if let localEscapeMonitor {
            NSEvent.removeMonitor(localEscapeMonitor)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    public func refreshPermissions() {
        let nowGranted = CGPreflightListenEventAccess()
        let permissionChanged = (nowGranted != inputMonitoringGranted)
        inputMonitoringGranted = nowGranted
        let needsTapActivation = currentSettings.singleModifierTrigger != .none
            && nowGranted
            && (eventTap == nil || !(eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false))
        if permissionChanged || needsTapActivation {
            configureSingleModifierTap(currentSettings.singleModifierTrigger)
        }
    }

    public func requestInputMonitoringPermission() {
        _ = CGRequestListenEventAccess()
        refreshPermissions()
    }

    public func applySettings(_ settings: AppSettings) {
        let chordChanged = !isRevertingHotKey && (settings.hotKey != activeHotKeyBinding || hotKeyRef == nil)
        let singleModChanged = settings.singleModifierTrigger != activeSingleModifier
        currentSettings = settings

        if chordChanged {
            registerHotKey(settings.hotKey)
        }
        if singleModChanged {
            configureSingleModifierTap(settings.singleModifierTrigger)
        }
    }

    // MARK: - Carbon Chord HotKey

    private func installCarbonHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return OSStatus(eventNotHandledErr) }
                let kind = GetEventKind(eventRef)
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        manager.handleCarbonHotKey(id: hotKeyID, kind: kind)
                    }
                } else {
                    DispatchQueue.main.async {
                        manager.handleCarbonHotKey(id: hotKeyID, kind: kind)
                    }
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            chordRegistrationError = "Could not install hotkey handler (OSStatus \(status))."
        }
    }

    private func registerHotKey(_ binding: HotKeyBinding) {
        var candidateID = nextHotKeyID
        nextHotKeyID &+= 1
        if nextHotKeyID == 0 || nextHotKeyID == escapeHotKeyID { nextHotKeyID = 1 }
        if candidateID == escapeHotKeyID { candidateID &+= 1 }

        var newRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: hotKeySignature, id: candidateID)
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.carbonModifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &newRef
        )

        if status == noErr, let newRef {
            // If replacing an active chord while held, cancel held Push-to-Talk session ONLY if owned by this chord.
            if isChordHeld {
                if chordPressTriggerMode == .pushToTalk, let ownedSession = chordSessionID {
                    coordinator?.cancelDictation(expectedSessionID: ownedSession)
                }
                isChordHeld = false
                chordPressClock = nil
                chordSessionID = nil
            }
            // Unregister previous working shortcut ONLY after the replacement succeeds.
            if let existing = hotKeyRef {
                UnregisterEventHotKey(existing)
            }
            hotKeyRef = newRef
            activeHotKeyID = candidateID
            activeHotKeyBinding = binding
            chordRegistrationError = nil
        } else {
            chordRegistrationError = "Shortcut \(binding.displayString) is unavailable; previous shortcut kept."
            if let previous = activeHotKeyBinding, let coordinator, coordinator.settings.hotKey != previous {
                isRevertingHotKey = true
                coordinator.settings.hotKey = previous
                isRevertingHotKey = false
            }
        }
    }

    public func syncEscapeCancelRegistration(isSessionActive: Bool) {
        if isSessionActive {
            registerEscapeCancelHotKey()
        } else {
            unregisterEscapeCancelHotKey()
        }
    }

    private func registerEscapeCancelHotKey() {
        if escapeHotKeyRef == nil {
            var newRef: EventHotKeyRef?
            let id = EventHotKeyID(signature: hotKeySignature, id: escapeHotKeyID)
            let status = RegisterEventHotKey(
                53, // kVK_Escape
                0,
                id,
                GetApplicationEventTarget(),
                0,
                &newRef
            )
            if status == noErr, let newRef {
                escapeHotKeyRef = newRef
            }
        }
        if localEscapeMonitor == nil {
            localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == 53 && mods.isEmpty, self.coordinator?.phase.isSessionActive == true {
                    self.cancelFromEscapeKey()
                    return nil
                }
                return event
            }
        }
        isEscapeCancelRegistered = (escapeHotKeyRef != nil || localEscapeMonitor != nil)
    }

    private func unregisterEscapeCancelHotKey() {
        if let ref = escapeHotKeyRef {
            UnregisterEventHotKey(ref)
            escapeHotKeyRef = nil
        }
        if let monitor = localEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            localEscapeMonitor = nil
        }
        isEscapeCancelRegistered = false
    }

    private func cancelFromEscapeKey() {
        isChordHeld = false
        chordPressClock = nil
        chordSessionID = nil
        isSingleModHeld = false
        singleModPressClock = nil
        singleModSessionID = nil
        singleModInterrupted = false
        coordinator?.cancelDictation()
    }

    private func handleCarbonHotKey(id: EventHotKeyID, kind: UInt32) {
        guard id.signature == hotKeySignature, let coordinator else { return }

        if id.id == escapeHotKeyID {
            if kind == UInt32(kEventHotKeyPressed), coordinator.phase.isSessionActive {
                cancelFromEscapeKey()
            }
            return
        }

        guard id.id == activeHotKeyID else { return }

        if kind == UInt32(kEventHotKeyPressed) {
            guard !isChordHeld else { return }
            isChordHeld = true
            chordPressClock = ContinuousClock.now
            chordPressTriggerMode = currentSettings.triggerMode
            chordMinHoldMs = currentSettings.pushToTalkMinHoldMs

            switch chordPressTriggerMode {
            case .toggle:
                chordSessionID = nil
                coordinator.toggleDictation()
            case .pushToTalk:
                chordSessionID = coordinator.startDictation()
            }
        } else if kind == UInt32(kEventHotKeyReleased) {
            guard isChordHeld else { return }
            isChordHeld = false
            let heldSec = elapsedSeconds(since: chordPressClock)
            let mode = chordPressTriggerMode
            let sessionID = chordSessionID
            let minHoldMs = chordMinHoldMs
            chordPressClock = nil
            chordSessionID = nil

            if mode == .pushToTalk, let sessionID {
                let minSec = Double(minHoldMs) / 1000.0
                coordinator.stopDictation(
                    expectedSessionID: sessionID,
                    heldSeconds: heldSec,
                    minimumHoldSeconds: minSec
                )
            }
        }
    }

    // MARK: - Opt-in Single Modifier CGEventTap

    private func configureSingleModifierTap(_ trigger: SingleModifierTrigger) {
        if isSingleModHeld, singleModPressTriggerMode == .pushToTalk, let sessionID = singleModSessionID {
            coordinator?.cancelDictation(expectedSessionID: sessionID)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        eventTapActive = false
        singleModifierError = nil
        isSingleModHeld = false
        singleModInterrupted = false
        singleModPressClock = nil
        singleModSessionID = nil
        activeSingleModifier = trigger

        guard trigger != .none else { return }
        inputMonitoringGranted = CGPreflightListenEventAccess()
        guard inputMonitoringGranted else {
            singleModifierError = "Input Monitoring permission required."
            return
        }

        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let userData = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userData -> Unmanaged<CGEvent>? in
                guard let userData else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        manager.handleCGEvent(type: type, keyCode: keyCode, flags: flags)
                    }
                } else {
                    DispatchQueue.main.async {
                        manager.handleCGEvent(type: type, keyCode: keyCode, flags: flags)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: userData
        ) else {
            singleModifierError = "Could not start background event tap."
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        self.eventTapActive = true
    }

    private func handleCGEvent(type: CGEventType, keyCode: Int64, flags: CGEventFlags) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            cancelActivePushToTalkAndReset()
            return
        }

        guard activeSingleModifier != .none else { return }

        if type == .keyDown {
            if isSingleModHeld {
                singleModInterrupted = true
                if singleModPressTriggerMode == .pushToTalk, let sessionID = singleModSessionID {
                    coordinator?.cancelDictation(expectedSessionID: sessionID)
                    singleModSessionID = nil
                }
            }
            return
        }

        guard type == .flagsChanged else { return }

        let targetKeyCode: Int64
        let isPhysicalSideDown: Bool
        let cleanSolo: Bool
        let rawFlags = flags.rawValue

        switch activeSingleModifier {
        case .none:
            return
        case .rightOption:
            targetKeyCode = 61
            isPhysicalSideDown = (rawFlags & Self.rightOptionMask) != 0
            cleanSolo = flags.intersection([.maskControl, .maskShift, .maskCommand, .maskSecondaryFn]).isEmpty
                && (rawFlags & Self.leftOptionMask) == 0
        case .rightCommand:
            targetKeyCode = 54
            isPhysicalSideDown = (rawFlags & Self.rightCommandMask) != 0
            cleanSolo = flags.intersection([.maskControl, .maskShift, .maskAlternate, .maskSecondaryFn]).isEmpty
                && (rawFlags & Self.leftCommandMask) == 0
        case .fnGlobe:
            targetKeyCode = 63
            isPhysicalSideDown = flags.contains(.maskSecondaryFn)
            cleanSolo = flags.intersection([.maskControl, .maskShift, .maskCommand, .maskAlternate]).isEmpty
        }

        guard keyCode == targetKeyCode else {
            if isSingleModHeld {
                singleModInterrupted = true
                if singleModPressTriggerMode == .pushToTalk, let sessionID = singleModSessionID {
                    coordinator?.cancelDictation(expectedSessionID: sessionID)
                    singleModSessionID = nil
                }
            }
            return
        }

        if isPhysicalSideDown {
            guard !isSingleModHeld else { return }
            guard cleanSolo else {
                singleModInterrupted = true
                return
            }
            isSingleModHeld = true
            singleModInterrupted = false
            singleModPressClock = ContinuousClock.now
            singleModPressTriggerMode = currentSettings.triggerMode
            singleModMinHoldMs = currentSettings.pushToTalkMinHoldMs

            if singleModPressTriggerMode == .pushToTalk {
                singleModSessionID = coordinator?.startDictation()
            } else {
                singleModSessionID = nil
            }
        } else if isSingleModHeld {
            isSingleModHeld = false
            let wasClean = !singleModInterrupted
            let heldSec = elapsedSeconds(since: singleModPressClock)
            let mode = singleModPressTriggerMode
            let sessionID = singleModSessionID
            let minHoldMs = singleModMinHoldMs
            singleModInterrupted = false
            singleModPressClock = nil
            singleModSessionID = nil

            guard wasClean else {
                if mode == .pushToTalk, let sessionID {
                    coordinator?.cancelDictation(expectedSessionID: sessionID)
                }
                return
            }

            switch mode {
            case .toggle:
                coordinator?.toggleDictation()
            case .pushToTalk:
                if let sessionID {
                    let minSec = Double(minHoldMs) / 1000.0
                    coordinator?.stopDictation(
                        expectedSessionID: sessionID,
                        heldSeconds: heldSec,
                        minimumHoldSeconds: minSec
                    )
                }
            }
        }
    }

    private func elapsedSeconds(since start: ContinuousClock.Instant?) -> Double {
        guard let start else { return 0 }
        let dur = start.duration(to: ContinuousClock.now)
        return Double(dur.components.seconds) + Double(dur.components.attoseconds) / 1e18
    }

    private func observeWorkspaceLifecycle() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelActivePushToTalkAndReset()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconcileEventTapAfterWake()
            }
        }
        let resignObs = nc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelActivePushToTalkAndReset()
            }
        }
        let becomeObs = nc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconcileEventTapAfterWake()
            }
        }
        workspaceObservers = [sleepObs, wakeObs, resignObs, becomeObs]
    }

    private func reconcileEventTapAfterWake() {
        cancelActivePushToTalkAndReset()
        guard activeSingleModifier != .none else { return }
        if let tap = eventTap, CGEvent.tapIsEnabled(tap: tap) {
            eventTapActive = true
        } else {
            configureSingleModifierTap(activeSingleModifier)
        }
    }

    private func cancelActivePushToTalkAndReset() {
        let activeChordSession = (isChordHeld && chordPressTriggerMode == .pushToTalk) ? chordSessionID : nil
        let activeSingleSession = (isSingleModHeld && singleModPressTriggerMode == .pushToTalk) ? singleModSessionID : nil
        isChordHeld = false
        chordPressClock = nil
        chordSessionID = nil
        isSingleModHeld = false
        singleModPressClock = nil
        singleModSessionID = nil
        singleModInterrupted = false
        if let activeChordSession {
            coordinator?.cancelDictation(expectedSessionID: activeChordSession)
        }
        if let activeSingleSession {
            coordinator?.cancelDictation(expectedSessionID: activeSingleSession)
        }
    }
}
