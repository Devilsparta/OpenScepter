import Foundation

/// Single source of truth for the physical 3D stage part names and 5-group leader-line side layout
/// (aligned with official `.glb` meshes: node[4]="按键1"/A, node[5]="按键2"/B, node[6]="按键3"/C).
public enum ScepterStageLayoutSpec {
    /// Physical CAD part names mapped to UI control keys (`A`, `B`, `C`, `Wheel`, `Touch`).
    public static let partNames: [String: String] = [
        "shell": "外壳",
        "screen": "屏幕",
        "glass": "AG玻璃",
        "touch": "触控版",
        "A": "按键1",
        "B": "按键2",
        "C": "按键3",
        "wheel": "金属滑轮",
        "acoustic": "声学网",
        "typec": "typec接口金属边缘"
    ]

    /// Ordered left-side annotation control keys (top to bottom): Button B, Button C.
    public static let leftSideStageKeys: [String] = ["B", "C"]

    /// Ordered right-side annotation control keys (top to bottom): Button A, Wheel, Touchpad.
    public static let rightSideStageKeys: [String] = ["A", "Wheel", "Touch"]

    /// Returns `true` for right-side annotations that fade out when the slide-over inspector drawer opens.
    public static func isRightAnnotation(stageKey: String) -> Bool {
        switch stageKey {
        case "B", "C":
            return false
        case "A", "Wheel", "Touch":
            return true
        default:
            return true
        }
    }
}
