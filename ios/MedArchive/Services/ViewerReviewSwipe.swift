import CoreGraphics
import Foundation

/// 原件查看器「上滑进核对」手势判定（纯逻辑，便于单测锁定方向与边界）。
nonisolated enum ViewerReviewSwipe {
    static func shouldTrigger(
        translation: CGPoint,
        velocity: CGPoint,
        maxTouches: Int,
        zoomScale: CGFloat = 1,
        contentOffsetY: CGFloat = 0,
        contentHeight: CGFloat = 0,
        viewportHeight: CGFloat = 0,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0
    ) -> Bool {
        guard maxTouches == 1 else { return false }
        guard translation.y < -64 else { return false }
        guard abs(translation.y) > abs(translation.x) * 1.4 else { return false }
        guard translation.y < -110 || velocity.y < -450 else { return false }
        guard zoomScale <= 1.05 else { return false }

        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight - viewportHeight + bottomInset)
        return contentOffsetY >= maxOffset - 24
    }

    static func shouldTriggerPDF(
        translation: CGPoint,
        velocity: CGPoint,
        maxTouches: Int,
        isZoomed: Bool
    ) -> Bool {
        shouldTrigger(
            translation: translation,
            velocity: velocity,
            maxTouches: maxTouches,
            zoomScale: isZoomed ? 2 : 1
        )
    }
}
