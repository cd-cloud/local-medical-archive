import CoreGraphics
import Foundation

nonisolated enum ViewerReviewLockDecision: Equatable {
    case wait
    case follow
    case passThrough
}

nonisolated enum ViewerReviewDragEvent {
    case followBegan
    case changed(deltaY: CGFloat)
    case ended(velocityY: CGFloat)
    case cancelled
}

/// 原件查看器「上滑拉出核对面板」手势判定（纯逻辑，便于单测锁定方向与边界）。
nonisolated enum ViewerReviewSwipe {
    static func isAtBottom(
        contentOffsetY: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0
    ) -> Bool {
        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight - viewportHeight + bottomInset)
        return contentOffsetY >= maxOffset - 24
    }

    /// 实时跟手方向锁：每段手势只允许 undecided -> follow 或 undecided -> passThrough（一旦判死不再回头）。
    static func directionLock(
        translation: CGPoint,
        maxTouches: Int,
        zoomScale: CGFloat,
        atBottom: Bool
    ) -> ViewerReviewLockDecision {
        guard maxTouches == 1 else { return .passThrough }
        guard zoomScale <= 1.05 else { return .passThrough }
        if abs(translation.x) > 10 && abs(translation.x) >= abs(translation.y) {
            return .passThrough
        }
        if atBottom, translation.y < -12, -translation.y > abs(translation.x) * 1.4 {
            return .follow
        }
        if translation.y > 18 {
            return .passThrough
        }
        if abs(translation.x) > 18 && abs(translation.x) > abs(translation.y) {
            return .passThrough
        }
        return .wait
    }

    /// 松手吸附：返回 true 表示展开核对，false 表示收起到大图。位移以手指相对拖动起点的净位移计（向上为负）。
    static func shouldSettleOpen(
        startedOpen: Bool,
        translationY: CGFloat,
        velocityY: CGFloat,
        closedHeight: CGFloat
    ) -> Bool {
        let h = max(closedHeight, 1)
        if !startedOpen {
            return translationY < -h * 0.22 || (translationY < -55 && velocityY < -450)
        }
        return !(translationY > h * 0.22 || (translationY > 50 && velocityY > 450))
    }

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

        return isAtBottom(
            contentOffsetY: contentOffsetY,
            contentHeight: contentHeight,
            viewportHeight: viewportHeight,
            topInset: topInset,
            bottomInset: bottomInset
        )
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
