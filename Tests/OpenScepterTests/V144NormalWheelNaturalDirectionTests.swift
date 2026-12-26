import AppKit
import Testing
@testable import OpenScepterCore

@Suite("v1.4.4 independent normal wheel direction")
@MainActor
struct V144NormalWheelNaturalDirectionTests {
    private func wheel(_ delta: Int32 = -3, units: CGScrollEventUnit = .line, horizontal: Int32 = 0) throws -> CGEvent {
        try #require(CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: horizontal == 0 ? 1 : 2,
                             wheel1: delta, wheel2: horizontal, wheel3: 0))
    }

    @Test(arguments: [Int32(-3), 3])
    func reversesEveryPrecisionExactlyOnce(delta: Int32) throws {
        let event = try wheel(delta)
        let lines = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let points = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let original = try #require(NSEvent(cgEvent: event))
        let deltaY = original.deltaY
        let scrollingDeltaY = original.scrollingDeltaY
        #expect(lines == Int64(delta))
        #expect(deltaY != 0 && scrollingDeltaY != 0)

        #expect(HotkeyInterceptor.invertDiscreteScrollWheelEventIfNeeded(event))
        #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -lines)
        #expect(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == -fixed)
        #expect(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) == -points)
        let reversed = try #require(NSEvent(cgEvent: event))
        #expect(reversed.deltaY == -deltaY)
        #expect(reversed.scrollingDeltaY == -scrollingDeltaY)
        #expect(event.getIntegerValueField(.eventSourceUserData) == OpenScepterEventTag.userDataValue)
        let once = try #require(event.data as Data?)
        #expect(!HotkeyInterceptor.invertDiscreteScrollWheelEventIfNeeded(event))
        #expect(event.data as Data? == once)
    }

    @Test func preservesFractionalPrecisionAndHorizontalAxis() throws {
        let event = try wheel(horizontal: 5)
        let accelerated = try #require(CGEventField(rawValue: 176))
        let raw = try #require(CGEventField(rawValue: 178))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -3.25)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: -37)
        event.setDoubleValueField(accelerated, value: -2.75)
        event.setDoubleValueField(raw, value: -6.5)
        let fields: [CGEventField] = [.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
                                      .scrollWheelEventPointDeltaAxis2]
        let horizontal = fields.map { event.getDoubleValueField($0) }
        #expect(HotkeyInterceptor.invertDiscreteScrollWheelEventIfNeeded(event))
        #expect(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 3.25)
        #expect(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) == 37)
        #expect(event.getDoubleValueField(accelerated) == 2.75)
        #expect(event.getDoubleValueField(raw) == 6.5)
        #expect(fields.map { event.getDoubleValueField($0) } == horizontal)
    }

    @Test(arguments: [UInt32(176), 178])
    func extendedVerticalDeltaAloneIsNotAnEmptyEvent(fieldID: UInt32) throws {
        let event = try wheel(0)
        let field = try #require(CGEventField(rawValue: fieldID))
        event.setDoubleValueField(field, value: 1.25)
        #expect(HotkeyInterceptor.invertDiscreteScrollWheelEventIfNeeded(event))
        #expect(event.getDoubleValueField(field) == -1.25)
        #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 0)
    }

    @Test func ignoresContinuousPhasedTaggedAndNonVerticalEvents() throws {
        let pixel = try wheel(units: .pixel)
        try #require(pixel.getIntegerValueField(.scrollWheelEventIsContinuous) != 0)
        let gesture = try wheel()
        gesture.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        let momentum = try wheel()
        momentum.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
        let tagged = try wheel()
        tagged.setIntegerValueField(.eventSourceUserData, value: OpenScepterEventTag.userDataValue)
        let interceptor = HotkeyInterceptor()
        interceptor.isReverseNormalWheelEnabled = { true }
        for event in [pixel, gesture, momentum, tagged, try wheel(0), try wheel(0, horizontal: 5)] {
            let before = try #require(event.data as Data?)
            #expect(!HotkeyInterceptor.invertDiscreteScrollWheelEventIfNeeded(event))
            let result = interceptor.handleCGEvent(type: .scrollWheel, event: event)
            #expect(result?.takeUnretainedValue() === event)
            #expect(event.data as Data? == before)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func switcherConsumesOriginalDeltaAndAppliesOnlyItsOwnPreference(normal: Bool, switcher: Bool) throws {
        let config = AppConfig(reverseSwitcherWheelDirection: switcher, reverseNormalWheelDirection: normal)
        let interceptor = HotkeyInterceptor()
        interceptor.normalWheelSource = WhisPromptWheelSource { $0 == 0x1_0000_0010 }
        var normalChecks = 0
        interceptor.isReverseNormalWheelEnabled = {
            normalChecks += 1
            return config.shouldReverseNormalWheel
        }
        var quantizer = SwitcherScrollQuantizer()
        var steps: [Int] = []
        interceptor.onSwitcherScrollEvent = { delta, continuous, phase, momentum in
            steps.append(quantizer.handleCGScrollEvent(
                delta: delta, isContinuous: continuous, scrollPhase: phase, momentumPhase: momentum,
                now: 1, reverseDirection: config.reverseSwitcherWheelDirection
            ))
        }
        interceptor.isSwitcherActive = { true }
        let event = try wheel()
        event.setIntegerValueField(try #require(WhisPromptWheelSource.senderField), value: 0x1_0000_0010)
        let before = try #require(event.data as Data?)
        #expect(interceptor.handleCGEvent(type: .scrollWheel, event: event) == nil)
        #expect(normalChecks == 0)
        #expect(event.data as Data? == before)
        #expect(steps == [switcher ? -1 : 1])

        interceptor.isSwitcherActive = { false }
        let result = interceptor.handleCGEvent(type: .scrollWheel, event: event)
        #expect(result?.takeUnretainedValue() === event)
        #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == (normal ? 3 : -3))
        #expect(normalChecks == 1)
        #expect(steps.count == 1)
    }

    @Test func onlyTheReceiverWheelIsReversedAcrossDeviceChanges() throws {
        let interceptor = HotkeyInterceptor()
        interceptor.isReverseNormalWheelEnabled = { true }
        let field = try #require(WhisPromptWheelSource.senderField)
        var lookups: [UInt64] = []
        interceptor.normalWheelSource = WhisPromptWheelSource { id in
            lookups.append(id)
            switch id {
            case 0x1_0000_0001, 0x3_0000_0001: return true
            case 0x2_0000_0001: return false
            default: return nil
            }
        }
        for (sender, reverse) in [(Int64(0x1_0000_0001), true), (0x1_0000_0001, true),
                                  (0x2_0000_0001, false), (0, false), (99, false),
                                  (99, false), (0x3_0000_0001, true)] {
            let event = try wheel(horizontal: 2)
            event.setIntegerValueField(field, value: sender)
            let before = event.data as Data?
            _ = interceptor.handleCGEvent(type: .scrollWheel, event: event)
            #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == (reverse ? 3 : -3))
            #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 2)
            if !reverse { #expect(event.data as Data? == before) }
        }
        #expect(lookups == [0x1_0000_0001, 0x2_0000_0001, 99, 99, 0x3_0000_0001])
    }

    @Test func pausedAndKeyboardOnlyModesPassThrough() throws {
        let interceptor = HotkeyInterceptor()
        for config in [AppConfig(isEnabled: false), AppConfig(standaloneKeyboardMode: true)] {
            #expect(config.reverseNormalWheelDirection)
            #expect(!config.shouldReverseNormalWheel)
            interceptor.isEnabled = config.isEnabled
            interceptor.isReverseNormalWheelEnabled = { config.shouldReverseNormalWheel }
            let event = try wheel()
            let before = try #require(event.data as Data?)
            let result = interceptor.handleCGEvent(type: .scrollWheel, event: event)
            #expect(result?.takeUnretainedValue() === event)
            #expect(event.data as Data? == before)
        }
    }

    @Test func migrationPreservesExplicitOptOutAndPersistsBothPreferences() throws {
        #expect(AppConfig().reverseNormalWheelDirection)
        #expect(AppConfig().didMigrateV144NormalWheelNaturalDirection)
        let decoder = JSONDecoder()
        for json in [
            #"{"reverseNormalWheelDirection":false}"#,
            #"{"didMigrateV144NormalWheelNaturalDirection":false,"reverseNormalWheelDirection":false}"#
        ] {
            let saved = try decoder.decode(AppConfig.self, from: Data(json.utf8))
            #expect(!saved.reverseNormalWheelDirection)
            #expect(saved.didMigrateV144NormalWheelNaturalDirection)
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        let legacy = """
        {"reverseSwitcherWheelDirection":true,"didMigrateButtonCLongPressSkillPicker":true,
         "didMigrateV140GlobalAndGentleSkill":true,"didMigrateV142DeepSeekFlashModel":true}
        """
        try Data(legacy.utf8).write(to: file)
        let store = ConfigStore(baseDirectory: dir, whisPromptSupportDirectory: dir)
        #expect(store.config.reverseNormalWheelDirection)
        #expect(store.config.reverseSwitcherWheelDirection)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(saved["didMigrateV144NormalWheelNaturalDirection"] as? Bool == true)
        #expect(saved["reverseNormalWheelDirection"] as? Bool == true)
        store.update { $0.reverseNormalWheelDirection = false }
        store.load()
        #expect(!store.config.reverseNormalWheelDirection)
        #expect(store.config.reverseSwitcherWheelDirection)
        #expect(store.config.didMigrateV144NormalWheelNaturalDirection)
    }
}
