import Foundation

/// MCCS VCP (Virtual Control Panel) codes.
///
/// These are the controls a monitor's own on-screen menu exposes. Only a
/// subset is implemented by any given panel, which is what the capability
/// string is for.
public struct VCP: Hashable, Sendable {
    public let code: UInt8
    public let name: String
    /// A continuous control has a meaningful 0...max range; an enumerated one
    /// takes specific values and `max` means nothing.
    public let isContinuous: Bool

    public init(code: UInt8, name: String, isContinuous: Bool) {
        self.code = code
        self.name = name
        self.isContinuous = isContinuous
    }

    // MARK: Picture

    public static let luminance = VCP(code: 0x10, name: "brightness", isContinuous: true)
    public static let contrast = VCP(code: 0x12, name: "contrast", isContinuous: true)
    public static let redGain = VCP(code: 0x16, name: "red-gain", isContinuous: true)
    public static let greenGain = VCP(code: 0x18, name: "green-gain", isContinuous: true)
    public static let blueGain = VCP(code: 0x1A, name: "blue-gain", isContinuous: true)
    public static let sharpness = VCP(code: 0x87, name: "sharpness", isContinuous: true)
    public static let backlightLevel = VCP(code: 0x6B, name: "backlight", isContinuous: true)

    // MARK: Audio

    public static let audioSpeakerVolume = VCP(code: 0x62, name: "volume", isContinuous: true)
    public static let audioMute = VCP(code: 0x8D, name: "mute", isContinuous: false)
    public static let audioTreble = VCP(code: 0x8F, name: "treble", isContinuous: true)
    public static let audioBass = VCP(code: 0x91, name: "bass", isContinuous: true)

    // MARK: Device

    public static let inputSource = VCP(code: 0x60, name: "input", isContinuous: false)
    public static let powerMode = VCP(code: 0xD6, name: "power", isContinuous: false)
    public static let colorPreset = VCP(code: 0x14, name: "color-preset", isContinuous: false)
    public static let orientation = VCP(code: 0xAA, name: "orientation", isContinuous: false)
    public static let osdLanguage = VCP(code: 0xCC, name: "osd-language", isContinuous: false)
    public static let factoryReset = VCP(code: 0x04, name: "factory-reset", isContinuous: false)
    public static let restoreBrightnessContrast = VCP(
        code: 0x05, name: "restore-brightness-contrast", isContinuous: false)

    /// Every control this tool knows how to name.
    public static let known: [VCP] = [
        .factoryReset, .restoreBrightnessContrast, .luminance, .contrast, .colorPreset, .redGain,
        .greenGain, .blueGain, .inputSource, .audioSpeakerVolume, .backlightLevel, .sharpness,
        .audioMute, .audioTreble, .audioBass, .orientation, .osdLanguage, .powerMode,
    ]

    public static func named(_ name: String) -> VCP? {
        let needle = name.lowercased()
        if let match = known.first(where: { $0.name == needle }) { return match }
        // Accept a raw code too: `0x10`, `10`, `16`.
        if needle.hasPrefix("0x"), let code = UInt8(needle.dropFirst(2), radix: 16) {
            return known.first { $0.code == code }
                ?? VCP(code: code, name: String(format: "0x%02X", code), isContinuous: true)
        }
        if let code = UInt8(needle, radix: 16), needle.count == 2 {
            return known.first { $0.code == code }
                ?? VCP(code: code, name: String(format: "0x%02X", code), isContinuous: true)
        }
        return nil
    }

    public static func named(code: UInt8) -> VCP {
        known.first { $0.code == code }
            ?? VCP(code: code, name: String(format: "0x%02X", code), isContinuous: true)
    }

    public var codeText: String { String(format: "0x%02X", code) }
}

/// Values for VCP 0x60, Input Source.
public enum InputSource: UInt16, CaseIterable, Sendable {
    case analog1 = 0x01
    case analog2 = 0x02
    case dvi1 = 0x03
    case dvi2 = 0x04
    case composite1 = 0x05
    case composite2 = 0x06
    case sVideo1 = 0x07
    case sVideo2 = 0x08
    case tuner1 = 0x09
    case tuner2 = 0x0A
    case tuner3 = 0x0B
    case component1 = 0x0C
    case component2 = 0x0D
    case component3 = 0x0E
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    /// USB-C alternate mode. Not in the MCCS standard, but LG, Dell and
    /// others agree on it.
    case usbC = 0x1B

    public var name: String {
        switch self {
        case .analog1: return "vga-1"
        case .analog2: return "vga-2"
        case .dvi1: return "dvi-1"
        case .dvi2: return "dvi-2"
        case .composite1: return "composite-1"
        case .composite2: return "composite-2"
        case .sVideo1: return "s-video-1"
        case .sVideo2: return "s-video-2"
        case .tuner1: return "tuner-1"
        case .tuner2: return "tuner-2"
        case .tuner3: return "tuner-3"
        case .component1: return "component-1"
        case .component2: return "component-2"
        case .component3: return "component-3"
        case .displayPort1: return "displayport-1"
        case .displayPort2: return "displayport-2"
        case .hdmi1: return "hdmi-1"
        case .hdmi2: return "hdmi-2"
        case .usbC: return "usb-c"
        }
    }

    public static func named(_ name: String) -> InputSource? {
        let needle = name.lowercased()
        if let match = allCases.first(where: { $0.name == needle }) { return match }
        if needle.hasPrefix("0x"), let raw = UInt16(needle.dropFirst(2), radix: 16) {
            return InputSource(rawValue: raw)
        }
        return nil
    }
}

/// Values for VCP 0xD6, Power Mode.
public enum PowerMode: UInt16, CaseIterable, Sendable {
    case on = 0x01
    case standby = 0x02
    case suspend = 0x03
    case off = 0x04
    /// Hard power off. Many monitors cannot be woken from this over DDC, so
    /// the display stays dark until someone presses its button.
    case hardOff = 0x05

    public var name: String {
        switch self {
        case .on: return "on"
        case .standby: return "standby"
        case .suspend: return "suspend"
        case .off: return "off"
        case .hardOff: return "hard-off"
        }
    }

    /// `true` for the modes a display may not come back from over DDC.
    public var mayNeedPhysicalWake: Bool { self == .hardOff }

    public static func named(_ name: String) -> PowerMode? {
        allCases.first { $0.name == name.lowercased() }
    }
}
