import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

/// Used synchronously on the event tap's main run loop. HID service IDs
/// change on reconnect, so cache only the most recent successful lookup.
struct WhisPromptWheelSource {
    // Undocumented CGEvent field: the sending HID service's IORegistry ID.
    // If macOS doesn't supply it, leave the user's scrolling untouched.
    static let senderField = CGEventField(rawValue: 87)
    private var last: (sender: UInt64, matches: Bool)?
    private let lookup: (UInt64) -> Bool?

    init(lookup: @escaping (UInt64) -> Bool? = WhisPromptWheelSource.matchesReceiver) {
        self.lookup = lookup
    }

    mutating func matches(_ event: CGEvent) -> Bool {
        guard let field = Self.senderField else { return false }
        let sender = UInt64(bitPattern: event.getIntegerValueField(field))
        guard sender != 0 else { return false }
        if let last, last.sender == sender { return last.matches }
        guard let matches = lookup(sender) else { return false }
        last = (sender, matches)
        return matches
    }

    private static func matchesReceiver(_ sender: UInt64) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        func property(_ key: String) -> AnyObject? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        guard let vendor = property(kIOHIDVendorIDKey) as? NSNumber,
              let product = property(kIOHIDProductIDKey) as? NSNumber else { return nil }
        // Generic ESP32 receivers can share these USB IDs.
        guard vendor.intValue == DeviceTelemetryMonitor.vendorID,
              product.intValue == DeviceTelemetryMonitor.productID else { return false }
        guard let name = property(kIOHIDProductKey) as? String else { return nil }
        return name.localizedCaseInsensitiveContains("WhisPrompt")
    }
}
