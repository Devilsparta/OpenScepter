import Cocoa
import Foundation

/// Formats live streaming ASR transcripts with a sliding tail window so long utterances
/// always reveal incoming words on the right without tail truncation freeze.
public enum HUDTextFormatter {
    public static func slidingTail(_ text: String, maxChars: Int = 46) -> String {
        guard maxChars > 0 else { return "" }
        if text.count <= maxChars {
            return text
        }
        return "…" + String(text.suffix(maxChars))
    }
}

/// Pure AppKit coordinate placement math for positioning the floating HUD panel
/// relative to a focused input field's screen rect (or bottom-dock fallback).
public enum HUDAnchorPlacement {
    public struct BleedInsets: Equatable, Sendable {
        public let horizontal: CGFloat
        public let top: CGFloat
        public let bottom: CGFloat

        public init(horizontal: CGFloat = 24, top: CGFloat = 16, bottom: CGFloat = 30) {
            self.horizontal = horizontal
            self.top = top
            self.bottom = bottom
        }
    }

    /// Computes the target `NSRect` for a floating HUD panel of `panelSize`:
    /// - When `anchorRect` is present: places the visible card 14pt above `anchorRect.maxY`
    ///   (horizontally centered on `anchorRect.midX` and clamped inside `visibleFrame.insetBy(dx: 12, dy: 12)`).
    ///   If insufficient room exists above `anchorRect`, flips to 14pt below `anchorRect.minY`.
    /// - When `anchorRect` is `nil`: places the visible card horizontally centered on `visibleFrame`,
    ///   72pt above `visibleFrame.minY` (golden sightline right above Antigravity / IDE bottom composers).
    public static func computePanelFrame(
        panelSize: CGSize,
        anchorRect: NSRect?,
        visibleFrame: NSRect,
        bleed: BleedInsets = BleedInsets(),
        verticalGap: CGFloat = 14,
        screenPadding: CGFloat = 12,
        fallbackDockOffset: CGFloat = 72
    ) -> NSRect {
        let safeBounds = visibleFrame.insetBy(dx: screenPadding, dy: screenPadding)
        let cardWidth = max(1, panelSize.width - bleed.horizontal * 2)
        let cardHeight = max(1, panelSize.height - bleed.top - bleed.bottom)

        var cardOriginX: CGFloat
        var cardOriginY: CGFloat

        if let anchor = anchorRect {
            cardOriginX = anchor.midX - cardWidth / 2.0
            let aboveY = anchor.maxY + verticalGap
            if aboveY + cardHeight <= safeBounds.maxY {
                cardOriginY = aboveY
            } else {
                let belowY = anchor.minY - verticalGap - cardHeight
                cardOriginY = belowY
            }
        } else {
            cardOriginX = visibleFrame.midX - cardWidth / 2.0
            cardOriginY = visibleFrame.minY + fallbackDockOffset
        }

        // Clamp visible card within safeBounds
        let maxCardX = max(safeBounds.minX, safeBounds.maxX - cardWidth)
        let maxCardY = max(safeBounds.minY, safeBounds.maxY - cardHeight)
        cardOriginX = min(max(cardOriginX, safeBounds.minX), maxCardX)
        cardOriginY = min(max(cardOriginY, safeBounds.minY), maxCardY)

        let panelX = cardOriginX - bleed.horizontal
        let panelY = cardOriginY - bleed.bottom
        return NSRect(x: panelX, y: panelY, width: panelSize.width, height: panelSize.height)
    }
}
