import CoreAudio
import IOKit

/// Claude Code records from the system default input, so dictation picks its microphone by moving
/// the default for the length of a dictation and moving it back afterwards. That is how a
/// microphone chosen in the menu is used, and how Automatic keeps Bluetooth headphones out of the
/// headset profile, which drops them to call-quality sound for as long as their mic is open.
enum InputChoice {
    struct Device: Equatable {
        let id: AudioDeviceID
        let transport: UInt32
        /// Stable across reconnects and restarts, unlike `id`.
        var uid = ""
        var name = ""
        /// A built-in input that is not the Mac's own microphone, as a headset in the headphone
        /// jack is. It keeps working with the lid closed.
        var jack = false
    }

    /// What a dictation records from, and why when that is not the input asked for: the one
    /// chosen in the menu, or under Automatic the default.
    struct Choice: Equatable {
        /// nil when every input left records only silence.
        var device: Device?
        var reason: Reason?
    }

    enum Reason: Equatable {
        /// Another app is recording from the default, as on a call: moving it would move that
        /// app's microphone too.
        case inUse
        /// The lid is closed, and the Mac's own microphone records only silence then.
        case lidClosed
        /// macOS would not make the input picked the default, so the default stays.
        case refused
    }

    private static let bluetooth: Set<UInt32> = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
    private static let wired: Set<UInt32> = [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeFireWire,
                                             kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypePCI]
    /// Inputs that carry another app's sound, or combine others, the silent one among them.
    private static let unheard: Set<UInt32> = [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
                                               kAudioDeviceTransportTypeAutoAggregate]

    static func isBluetooth(_ transport: UInt32) -> Bool {
        bluetooth.contains(transport)
    }

    /// Whether `device` records only silence: the Mac's own microphone with the lid closed. It is
    /// still listed, so nothing else gives it away.
    static func isSilenced(_ device: Device, lidClosed: Bool) -> Bool {
        lidClosed && device.transport == kAudioDeviceTransportTypeBuiltIn && !device.jack
    }

    /// What to dictate from, given the default input `current`. `chosen` is the UID picked in the
    /// menu, nil for Automatic; a chosen microphone that is not connected falls back to Automatic.
    /// `currentBusy` means another app is recording from the default, as on a call: it stays, and
    /// the chosen microphone waits. Whatever would be used, the Mac's own microphone with the lid
    /// closed gives way to one that hears.
    static func choice(for current: Device, among inputs: [Device], chosen: String?, keepQuality: Bool,
                       lidClosed: Bool, currentBusy: Bool) -> Choice {
        let asked = chosen.flatMap { uid in inputs.first { $0.uid == uid } }
        if currentBusy {
            if isSilenced(current, lidClosed: lidClosed) { return Choice(device: nil, reason: .lidClosed) }
            return Choice(device: current, reason: asked.map { $0.id != current.id } == true ? .inUse : nil)
        }
        let wanted = asked ?? (keepQuality ? replacement(for: current, among: inputs, lidClosed: lidClosed) : nil) ?? current
        guard isSilenced(wanted, lidClosed: lidClosed) else { return Choice(device: wanted, reason: nil) }
        return Choice(device: standIn(among: inputs, preferring: current, lidClosed: lidClosed), reason: .lidClosed)
    }

    /// What a dictation records from when macOS refuses to move the default input: the default,
    /// `current`, after all, and saying so, since it is not the input picked. Unless that is the
    /// Mac's own microphone with the lid closed, which would record only silence: then nothing.
    static func refused(current: Device, lidClosed: Bool) -> Choice {
        Choice(device: isSilenced(current, lidClosed: lidClosed) ? nil : current, reason: .refused)
    }

    /// A wired microphone in place of a Bluetooth headset's, or nil for anything else.
    static func replacement(for current: Device, among inputs: [Device], lidClosed: Bool) -> Device? {
        guard isBluetooth(current.transport) else { return nil }
        return inputs.first { wired.contains($0.transport) }
            ?? inputs.first { $0.transport == kAudioDeviceTransportTypeBuiltIn && !isSilenced($0, lidClosed: lidClosed) }
    }

    /// What hears in place of the silenced built-in microphone: a wired one, then any other real
    /// one, then Bluetooth headphones, whose call-quality sound still beats silence. Within each,
    /// the current default first, so it moves only when it must, then the system's order.
    static func standIn(among inputs: [Device], preferring current: Device, lidClosed: Bool) -> Device? {
        func rank(_ device: Device) -> Int? {
            if isSilenced(device, lidClosed: lidClosed) || unheard.contains(device.transport) { return nil }
            if wired.contains(device.transport) || device.transport == kAudioDeviceTransportTypeBuiltIn { return 0 }
            return isBluetooth(device.transport) ? 2 : 1
        }
        return inputs.compactMap { device in rank(device).map { (device, $0, device.id == current.id ? 0 : 1) } }
            .min { ($0.1, $0.2) < ($1.1, $1.2) }?.0
    }
}

/// Moves the system default input for the length of a dictation, and back afterwards.
final class MicrophoneSwitch {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    /// The default input before dictation, and the one dictation moved it to.
    private var moved: (original: AudioDeviceID, replacement: AudioDeviceID)?
    /// What the dictation in progress records from. Asked again mid-dictation, the answer would
    /// change: the default has moved, and Claude Code is recording from it.
    private var engaged: InputChoice.Choice?

    /// Moves the default input for a dictation, and says what it records from. A choice with no
    /// device means every input left records only silence: nothing was moved, and the dictation
    /// should not start. nil when there is no default input to read.
    @discardableResult
    func engage(chosen: String?, keepQuality: Bool) -> InputChoice.Choice? {
        if let engaged { return engaged }
        guard let current = Self.defaultInput(), var choice = Self.choice(for: current, chosen: chosen, keepQuality: keepQuality)
        else { return nil }
        if let device = choice.device, device.id != current.id {
            if Self.setDefaultInput(device.id) {
                moved = (current.id, device.id)
            } else {
                // Refused: dictation records from the default after all, which may be silent.
                choice = InputChoice.refused(current: current, lidClosed: Self.lidClosed())
            }
        }
        engaged = choice
        return choice
    }

    func release() {
        engaged = nil
        guard let moved else { return }
        self.moved = nil
        // If the user picked another input meanwhile, keep their choice.
        if Self.defaultInput()?.id == moved.replacement {
            _ = Self.setDefaultInput(moved.original)
        }
    }

    /// What dictation records from: the dictation in progress, or else the next one as things
    /// stand. The menu reads this, so it names the same input the dictation uses.
    func current(chosen: String?, keepQuality: Bool) -> InputChoice.Choice? {
        engaged ?? Self.defaultInput().flatMap { Self.choice(for: $0, chosen: chosen, keepQuality: keepQuality) }
    }

    private static func choice(for current: InputChoice.Device, chosen: String?, keepQuality: Bool) -> InputChoice.Choice? {
        InputChoice.choice(for: current, among: inputs(), chosen: chosen, keepQuality: keepQuality,
                           lidClosed: lidClosed(), currentBusy: recordingElsewhere(current.id))
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Every property read here is a UInt32: a device ID, a transport type or a flag.
    private static func value(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = address(selector, scope: scope)
        var result: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr ? result : nil
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    /// The data source of the Mac's own microphone, 'imic'. A built-in input set to any other
    /// source is the headphone jack. One with no source at all counts as the microphone.
    private static let internalMicrophone: UInt32 = 0x696D_6963

    private static func device(_ id: AudioDeviceID) -> InputChoice.Device? {
        value(id, kAudioDevicePropertyTransportType).map {
            .init(id: id, transport: $0, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "",
                  name: string(id, kAudioObjectPropertyName) ?? "Microphone",
                  jack: $0 == kAudioDeviceTransportTypeBuiltIn
                      && value(id, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeInput)
                          .map { $0 != internalMicrophone } ?? false)
        }
    }

    /// Every object a property lists, such as the devices or the audio clients.
    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        guard var bytes = size(object, selector) else { return nil }
        var address = address(selector)
        var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &bytes, &ids) == noErr else { return nil }
        return ids
    }

    /// The size in bytes of a property's value, or nil if the object does not have it.
    private static func size(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr ? size : nil
    }

    private static func defaultInput() -> InputChoice.Device? {
        value(system, kAudioHardwarePropertyDefaultInputDevice).flatMap(device)
    }

    private static func setDefaultInput(_ id: AudioDeviceID) -> Bool {
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = id
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    /// Devices with at least one input stream that can be the default input, in the system's
    /// order. Some virtual inputs, such as Microsoft Teams Audio, refuse to be the default:
    /// choosing one would silently do nothing.
    static func inputs() -> [InputChoice.Device] {
        (objects(system, kAudioHardwarePropertyDevices) ?? []).filter { id in
            size(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput) ?? 0 > 0
                && value(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioObjectPropertyScopeInput) ?? 0 != 0
        }.compactMap(device)
    }

    /// Whether another app is recording from `id`, as on a call. The device's own flag is also
    /// raised by sound playing through it, as music through a headset does, so from macOS 14,
    /// which lists the audio clients, it counts only while some app has input running. That app's
    /// own device list is not trusted to name `id`: a call's voice processing can record through
    /// an aggregate of its own. Before macOS 14, running is taken to mean recording.
    private static func recordingElsewhere(_ id: AudioDeviceID) -> Bool {
        guard value(id, kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0 != 0 else { return false }
        guard let clients = objects(system, kAudioHardwarePropertyProcessObjectList) else { return true }
        return clients.contains { value($0, kAudioProcessPropertyIsRunningInput) ?? 0 != 0 }
    }

    /// Whether a laptop's lid is closed. A desktop Mac has no clamshell state, so it reads as open.
    private static func lidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(root) }
        let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return state?.takeRetainedValue() as? Bool ?? false
    }
}
