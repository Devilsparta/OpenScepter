import CoreGraphics
import Foundation

public enum KeyCodeNames {
    public static let keyA: UInt16 = 0
    public static let keyS: UInt16 = 1
    public static let keyZ: UInt16 = 6
    public static let keyC: UInt16 = 8
    public static let keyV: UInt16 = 9
    public static let keyW: UInt16 = 13
    public static let returnKey: UInt16 = 36
    public static let keyL: UInt16 = 37
    public static let keyK: UInt16 = 40
    public static let tab: UInt16 = 48
    public static let space: UInt16 = 49
    public static let deleteKey: UInt16 = 51
    public static let escape: UInt16 = 53
    public static let rightCommand: UInt16 = 54
    public static let leftCommand: UInt16 = 55
    public static let leftShift: UInt16 = 56
    public static let capsLock: UInt16 = 57
    public static let leftOption: UInt16 = 58
    public static let leftControl: UInt16 = 59
    public static let rightShift: UInt16 = 60
    public static let rightOption: UInt16 = 61
    public static let rightControl: UInt16 = 62
    public static let fnKey: UInt16 = 63
    public static let f17: UInt16 = 64
    public static let keypadEnter: UInt16 = 76
    public static let f18: UInt16 = 79
    public static let f19: UInt16 = 80
    public static let f20: UInt16 = 90
    public static let f5: UInt16 = 96
    public static let f6: UInt16 = 97
    public static let home: UInt16 = 115
    public static let pageUp: UInt16 = 116
    public static let forwardDelete: UInt16 = 117
    public static let end: UInt16 = 119
    public static let pageDown: UInt16 = 121
    public static let leftArrow: UInt16 = 123
    public static let rightArrow: UInt16 = 124
    public static let downArrow: UInt16 = 125
    public static let upArrow: UInt16 = 126

    /// Virtual keyCodes representing bare modifier keys.
    /// Supported as single-key push-to-talk triggers (e.g. Right Option 61 / Right Command 54),
    /// while ignored as standalone targets during combination shortcut recording.
    public static let modifierKeyCodes: Set<UInt16> = [
        54, 55, // Right/Left Command
        56, 60, // Left/Right Shift
        57,     // Caps Lock
        58, 61, // Left/Right Option
        59, 62, // Left/Right Control
        63      // Fn
    ]

    /// Returns the corresponding `CGEventFlags` mask for a modifier virtual keyCode.
    public static func modifierFlag(for keyCode: UInt16) -> CGEventFlags? {
        switch keyCode {
        case leftOption, rightOption:
            return .maskAlternate
        case leftCommand, rightCommand:
            return .maskCommand
        case leftControl, rightControl:
            return .maskControl
        case leftShift, rightShift:
            return .maskShift
        case fnKey:
            return .maskSecondaryFn
        default:
            return nil
        }
    }

    private static let map: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
        50: "`", 51: "Delete", 53: "Esc",
        54: "右 Command (⌘)", 55: "左 Command (⌘)",
        56: "左 Shift (⇧)", 57: "CapsLock",
        58: "左 Option (⌥)", 59: "左 Control (⌃)",
        60: "右 Shift (⇧)", 61: "右 Option (⌥)",
        62: "右 Control (⌃)", 63: "Fn",
        64: "F17", 65: ".", 67: "*", 69: "+", 71: "Clear", 75: "/", 76: "Enter",
        78: "-", 79: "F18", 80: "F19", 81: "=", 82: "0", 83: "1", 84: "2", 85: "3",
        86: "4", 87: "5", 88: "6", 89: "7", 90: "F20", 91: "8", 92: "9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        103: "F11", 105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        115: "Home", 116: "PgUp", 117: "ForwardDelete", 118: "F4", 119: "End",
        120: "F2", 121: "PgDn", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    private static let keycapMap: [UInt16: String] = [
        36: "Enter",
        51: "delete",
        54: "右⌘",
        55: "左⌘",
        56: "左⇧",
        58: "左⌥",
        59: "左⌃",
        60: "右⇧",
        61: "右⌥",
        62: "右⌃",
        63: "Fn",
        76: "Enter",
        117: "⌦"
    ]

    public static func name(for keyCode: UInt16) -> String {
        map[keyCode] ?? "Key(\(keyCode))"
    }

    /// Compact tactile keycap text shown inside UI `KeycapBadge` pills.
    public static func keycapLabel(for keyCode: UInt16) -> String {
        keycapMap[keyCode] ?? name(for: keyCode)
    }
}
