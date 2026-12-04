import CoreAudio

@main
struct InputChoiceTests {
    static func main() {
        let airPods = InputChoice.Device(id: 1, transport: kAudioDeviceTransportTypeBluetooth, uid: "air")
        let builtIn = InputChoice.Device(id: 2, transport: kAudioDeviceTransportTypeBuiltIn, uid: "bltn")
        let usb = InputChoice.Device(id: 3, transport: kAudioDeviceTransportTypeUSB, uid: "usb")
        let virtual = InputChoice.Device(id: 4, transport: kAudioDeviceTransportTypeVirtual, uid: "virt")
        let ble = InputChoice.Device(id: 5, transport: kAudioDeviceTransportTypeBluetoothLE, uid: "ble")
        let usb2 = InputChoice.Device(id: 6, transport: kAudioDeviceTransportTypeUSB, uid: "usb2")
        let jack = InputChoice.Device(id: 7, transport: kAudioDeviceTransportTypeBuiltIn, uid: "jack", jack: true)
        let camera = InputChoice.Device(id: 8, transport: kAudioDeviceTransportTypeContinuityCaptureWireless, uid: "cam")
        let aggregate = InputChoice.Device(id: 9, transport: kAudioDeviceTransportTypeAggregate, uid: "agg")

        func choice(_ current: InputChoice.Device, _ inputs: [InputChoice.Device], chosen: String? = nil,
                    keepQuality: Bool = true, lidClosed: Bool = false, busy: Bool = false) -> InputChoice.Choice {
            InputChoice.choice(for: current, among: inputs, chosen: chosen, keepQuality: keepQuality,
                               lidClosed: lidClosed, currentBusy: busy)
        }
        /// The input the default moves to, or nil when it stays.
        func choose(_ current: InputChoice.Device, _ inputs: [InputChoice.Device], chosen: String? = nil,
                    keepQuality: Bool = true, lidClosed: Bool = false, busy: Bool = false) -> InputChoice.Device? {
            let device = choice(current, inputs, chosen: chosen, keepQuality: keepQuality, lidClosed: lidClosed, busy: busy).device
            return device == current ? nil : device
        }

        // A headset moves to the built-in mic, and a wired mic wins over it.
        precondition(choose(airPods, [airPods, virtual, builtIn]) == builtIn)
        precondition(choose(ble, [ble, builtIn]) == builtIn)
        precondition(choose(airPods, [builtIn, airPods, usb]) == usb)
        // A closed lid leaves the built-in mic recording silence: use only a wired one, or else
        // the headset, which is what was asked for.
        precondition(choice(airPods, [airPods, builtIn], lidClosed: true) == .init(device: airPods, reason: nil))
        precondition(choose(airPods, [airPods, builtIn, usb], lidClosed: true) == usb)
        // A headset in the jack is built in, but the lid does not silence it.
        precondition(choose(airPods, [airPods, builtIn, jack], lidClosed: true) == jack)
        // A call already holds the headset mic. Under Automatic that is the default, as asked.
        precondition(choice(airPods, [airPods, builtIn], busy: true) == .init(device: airPods, reason: nil))
        // Anything but a headset stays, and a virtual input is never picked.
        precondition(choose(builtIn, [builtIn, usb]) == nil)
        precondition(choose(usb, [usb, builtIn]) == nil)
        precondition(choose(airPods, [airPods, virtual]) == nil)
        // With the switch off, Automatic leaves the headset alone.
        precondition(choose(airPods, [airPods, builtIn], keepQuality: false) == nil)

        // A microphone picked in the menu wins.
        precondition(choose(builtIn, [builtIn, usb], chosen: "usb") == usb)
        precondition(choose(airPods, [airPods, builtIn], chosen: "air") == nil)
        precondition(choose(airPods, [airPods, virtual], chosen: "virt", keepQuality: false) == virtual)
        precondition(choice(builtIn, [builtIn, usb], chosen: "usb").reason == nil)
        // Not connected: Automatic until it is back.
        precondition(choose(airPods, [airPods, builtIn], chosen: "usb") == builtIn)
        precondition(choose(builtIn, [builtIn], chosen: "usb") == nil)

        // The built-in mic as the default under Automatic, lid closed: a wired mic instead, then
        // any other real one, then Bluetooth, since call quality beats silence. Never a virtual
        // or aggregate input, which carries another app's sound or the silent mic itself.
        precondition(choice(builtIn, [builtIn, airPods, usb], lidClosed: true) == .init(device: usb, reason: .lidClosed))
        precondition(choice(builtIn, [builtIn, airPods, camera], lidClosed: true) == .init(device: camera, reason: .lidClosed))
        precondition(choice(builtIn, [builtIn, virtual, aggregate, airPods], lidClosed: true)
                        == .init(device: airPods, reason: .lidClosed))
        precondition(choice(builtIn, [builtIn, ble], keepQuality: false, lidClosed: true)
                        == .init(device: ble, reason: .lidClosed))
        // With the switch off too: the lid is not about headphones.
        precondition(choose(builtIn, [builtIn, usb], keepQuality: false, lidClosed: true) == usb)
        // Two wired mics: the first the system lists.
        precondition(choose(builtIn, [builtIn, usb2, usb], lidClosed: true) == usb2)
        // Nothing that hears: say so rather than record silence.
        precondition(choice(builtIn, [builtIn], lidClosed: true) == .init(device: nil, reason: .lidClosed))
        precondition(choice(builtIn, [builtIn, virtual], lidClosed: true) == .init(device: nil, reason: .lidClosed))
        // Lid open, or a Mac with no lid: the built-in mic is fine.
        precondition(choice(builtIn, [builtIn, airPods]) == .init(device: builtIn, reason: nil))

        // The built-in mic chosen in the menu, lid closed: the same stand-in, and the current
        // default first when it is as good as any, so nothing moves needlessly.
        precondition(choice(airPods, [airPods, builtIn, usb], chosen: "bltn", lidClosed: true)
                        == .init(device: usb, reason: .lidClosed))
        precondition(choice(usb, [usb2, builtIn, usb], chosen: "bltn", lidClosed: true)
                        == .init(device: usb, reason: .lidClosed))
        precondition(choice(airPods, [airPods, builtIn], chosen: "bltn", lidClosed: true)
                        == .init(device: airPods, reason: .lidClosed))
        precondition(choice(builtIn, [builtIn], chosen: "bltn", lidClosed: true) == .init(device: nil, reason: .lidClosed))
        // Another microphone chosen, lid closed: it is used as usual.
        precondition(choice(builtIn, [builtIn, usb], chosen: "usb", lidClosed: true) == .init(device: usb, reason: nil))

        // Never moved during a call on the default input, and a chosen microphone that therefore
        // waits says so.
        precondition(choose(builtIn, [builtIn, usb], chosen: "usb", busy: true) == nil)
        precondition(choice(builtIn, [builtIn, usb], chosen: "usb", busy: true) == .init(device: builtIn, reason: .inUse))
        precondition(choice(airPods, [airPods, builtIn, usb], chosen: "usb", busy: true)
                        == .init(device: airPods, reason: .inUse))
        // The call is on the chosen microphone: no difference to report.
        precondition(choice(usb, [builtIn, usb], chosen: "usb", busy: true) == .init(device: usb, reason: nil))
        // A chosen microphone that is unplugged is Automatic, which the default already is.
        precondition(choice(builtIn, [builtIn], chosen: "usb", busy: true) == .init(device: builtIn, reason: nil))
        // A call on the silenced built-in mic: still not moved, and not silence quietly either.
        precondition(choice(builtIn, [builtIn, usb], lidClosed: true, busy: true) == .init(device: nil, reason: .lidClosed))
        precondition(choice(builtIn, [builtIn, usb], chosen: "usb", lidClosed: true, busy: true)
                        == .init(device: nil, reason: .lidClosed))

        // macOS refuses to move the default: dictation records from the default after all, and
        // says why, rather than claiming the input it asked for.
        precondition(InputChoice.refused(current: airPods, lidClosed: false) == .init(device: airPods, reason: .refused))
        precondition(InputChoice.refused(current: builtIn, lidClosed: false) == .init(device: builtIn, reason: .refused))
        precondition(InputChoice.refused(current: jack, lidClosed: true) == .init(device: jack, reason: .refused))
        // The default is the built-in mic with the lid closed: the dictation does not start.
        precondition(InputChoice.refused(current: builtIn, lidClosed: true) == .init(device: nil, reason: .refused))
        print("InputChoiceTests passed")
    }
}
