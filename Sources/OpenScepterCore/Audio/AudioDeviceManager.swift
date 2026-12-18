import AudioToolbox
import CoreAudio
import Foundation

public struct AudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let isDefault: Bool
    public let isWhisPrompt: Bool

    public init(
        id: AudioDeviceID,
        uid: String,
        name: String,
        isDefault: Bool,
        isWhisPrompt: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
        self.isWhisPrompt = isWhisPrompt
    }
}

/// Enumerates CoreAudio input devices, prioritizes WhisPrompt USB microphone automatically,
/// falls back to the system default input device, and listens for hot-plug events in real time.
public final class AudioDeviceManager: ObservableObject {
    @Published public private(set) var inputDevices: [AudioInputDevice] = []
    @Published public private(set) var activeDevice: AudioInputDevice?

    public var preferredKeyword: String {
        didSet { resolveActiveDevice() }
    }

    public var manuallySelectedUID: String? {
        didSet { resolveActiveDevice() }
    }

    public var onActiveDeviceChanged: ((AudioInputDevice?) -> Void)?

    private let listenerQueue = DispatchQueue(label: "com.openscepter.audio.device-listener")
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?

    public init(
        preferredKeyword: String = "WhisPrompt",
        manuallySelectedUID: String? = nil
    ) {
        self.preferredKeyword = preferredKeyword
        self.manuallySelectedUID = manuallySelectedUID
        refreshDevices()
        installHotPlugListeners()
    }

    deinit {
        removeHotPlugListeners()
    }

    public func refreshDevices() {
        let defaultID = Self.defaultInputDeviceID()
        let allIDs = Self.allAudioDeviceIDs()
        var discovered: [AudioInputDevice] = []

        for deviceID in allIDs {
            guard Self.hasInputChannels(deviceID) else { continue }
            let uid = Self.stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID) ?? "\(deviceID)"
            let name = Self.stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) ?? "Unknown Microphone"
            let isWhisPrompt = Self.matchesPreferredKeyword(
                name: name,
                uid: uid,
                keyword: preferredKeyword
            )
            discovered.append(
                AudioInputDevice(
                    id: deviceID,
                    uid: uid,
                    name: name,
                    isDefault: deviceID == defaultID,
                    isWhisPrompt: isWhisPrompt
                )
            )
        }

        // Put WhisPrompt first, then system default, then alphabetical.
        discovered.sort { lhs, rhs in
            if lhs.isWhisPrompt != rhs.isWhisPrompt { return lhs.isWhisPrompt }
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let apply = {
            // A manual selection or hot-plug profile change can occur during enumeration.
            let resolved = self.selectDevice(from: discovered)
            let previous = self.activeDevice
            self.inputDevices = discovered
            self.activeDevice = resolved
            if previous?.id != resolved?.id || previous?.uid != resolved?.uid {
                self.onActiveDeviceChanged?(resolved)
            }
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    public func resolveActiveDevice() {
        let resolved = selectDevice(from: inputDevices)
        let apply = {
            let previous = self.activeDevice
            self.activeDevice = resolved
            if previous?.id != resolved?.id || previous?.uid != resolved?.uid {
                self.onActiveDeviceChanged?(resolved)
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func selectDevice(from devices: [AudioInputDevice]) -> AudioInputDevice? {
        if let manualUID = manuallySelectedUID, !manualUID.isEmpty,
           let matched = devices.first(where: { $0.uid == manualUID }) {
            return matched
        }
        if let whisPrompt = devices.first(where: { $0.isWhisPrompt }) {
            return whisPrompt
        }
        if let defaultDevice = devices.first(where: { $0.isDefault }) {
            return defaultDevice
        }
        return devices.first
    }

    private func installHotPlugListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshDevices()
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, listenerQueue, devicesBlock) == noErr {
            devicesListenerBlock = devicesBlock
        }

        var defaultInputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defaultBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshDevices()
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &defaultInputAddress, listenerQueue, defaultBlock) == noErr {
            defaultInputListenerBlock = defaultBlock
        }
    }

    private func removeHotPlugListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        if let block = devicesListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, listenerQueue, block)
            devicesListenerBlock = nil
        }

        if let block = defaultInputListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, listenerQueue, block)
            defaultInputListenerBlock = nil
        }
    }

    public static func matchesPreferredKeyword(name: String, uid: String, keyword: String) -> Bool {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return name.localizedCaseInsensitiveContains(trimmed)
            || uid.localizedCaseInsensitiveContains(trimmed)
    }

    // MARK: - CoreAudio Helpers

    private static func allAudioDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &ids
        ) == noErr else {
            return []
        }
        return ids
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return false
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawPtr) == noErr else {
            return false
        }

        let bufferList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        let totalChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        return totalChannels > 0
    }

    private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanagedString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &unmanagedString)
        guard status == noErr, let cfStr = unmanagedString?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }
}
