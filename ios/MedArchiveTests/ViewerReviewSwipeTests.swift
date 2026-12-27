import CoreGraphics
import Testing
@testable import MedArchive

struct ViewerReviewSwipeTests {
    @Test func plainUpwardSwipeTriggersReview() {
        #expect(ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: -8, y: -160),
            velocity: CGPoint(x: -20, y: -900),
            maxTouches: 1
        ))
    }

    @Test func slowLongDragStillTriggersWithoutVelocity() {
        #expect(ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 5, y: -135),
            velocity: CGPoint(x: 0, y: -80),
            maxTouches: 1
        ))
    }

    @Test func shortSlowDriftDoesNotTrigger() {
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 2, y: -75),
            velocity: CGPoint(x: 0, y: -120),
            maxTouches: 1
        ))
    }

    @Test func horizontalOrDiagonalPagingNeverTriggers() {
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: -220, y: -110),
            velocity: CGPoint(x: -1400, y: -500),
            maxTouches: 1
        ))
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 180, y: -70),
            velocity: CGPoint(x: 900, y: -600),
            maxTouches: 1
        ))
    }

    @Test func pullDownNeverTriggers() {
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 0, y: 200),
            velocity: CGPoint(x: 0, y: 1200),
            maxTouches: 1
        ))
    }

    @Test func pinchZoomAndZoomedPanDoNotTrigger() {
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 10, y: -180),
            velocity: CGPoint(x: 0, y: -800),
            maxTouches: 2
        ))
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 0, y: -200),
            velocity: CGPoint(x: 0, y: -900),
            maxTouches: 1,
            zoomScale: 2.2
        ))
    }

    @Test func longImageScrollsFirstAndTriggersOnlyAtBottom() {
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 0, y: -160),
            velocity: CGPoint(x: 0, y: -800),
            maxTouches: 1,
            contentOffsetY: 200,
            contentHeight: 2200,
            viewportHeight: 700
        ))
        #expect(!ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 0, y: -160),
            velocity: CGPoint(x: 0, y: -800),
            maxTouches: 1,
            contentOffsetY: 1460,
            contentHeight: 2200,
            viewportHeight: 700
        ))
        #expect(ViewerReviewSwipe.shouldTrigger(
            translation: CGPoint(x: 0, y: -160),
            velocity: CGPoint(x: 0, y: -800),
            maxTouches: 1,
            contentOffsetY: 1490,
            contentHeight: 2200,
            viewportHeight: 700
        ))
    }

    @Test func pdfOnlyTriggersWhenUnzoomed() {
        #expect(ViewerReviewSwipe.shouldTriggerPDF(
            translation: CGPoint(x: 0, y: -150),
            velocity: CGPoint(x: 0, y: -800),
            maxTouches: 1,
            isZoomed: false
        ))
        #expect(!ViewerReviewSwipe.shouldTriggerPDF(
            translation: CGPoint(x: 0, y: -150),
            velocity: CGPoint(x: 0, y: -800),
            maxTouches: 1,
            isZoomed: true
        ))
    }
}


extension ViewerReviewSwipeTests {
    @Test func liveDirectionLockFollowsUpwardOnlyWhenEligible() {
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: 2, y: -7), maxTouches: 1, zoomScale: 1, atBottom: true
        ) == .wait)
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: 2, y: -16), maxTouches: 1, zoomScale: 1, atBottom: true
        ) == .follow)
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: 0, y: -30), maxTouches: 1, zoomScale: 1, atBottom: false
        ) == .wait, "长图未滚到底时不抢长图阅读手势")
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: -6, y: -16), maxTouches: 1, zoomScale: 1, atBottom: true
        ) == .follow)
    }

    @Test func liveDirectionLockPassThroughNeverRecoversWithinGesture() {
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: -18, y: -2), maxTouches: 1, zoomScale: 1, atBottom: true
        ) == .passThrough, "横滑切单据/PDF 翻页一开始就锁定为放行")
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: 0, y: -160), maxTouches: 2, zoomScale: 1, atBottom: true
        ) == .passThrough, "双指捏合/平移不触发面板")
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: 0, y: -160), maxTouches: 1, zoomScale: 1.8, atBottom: true
        ) == .passThrough, "放大后单指拖动看细节不触发面板")
        #expect(ViewerReviewSwipe.directionLock(
            translation: CGPoint(x: 0, y: 25), maxTouches: 1, zoomScale: 1, atBottom: true
        ) == .passThrough, "向下拉不触发打开面板")
    }

    @Test func settleOpenMatchesXCUITestDragAndHumanFlick() {
        #expect(ViewerReviewSwipe.shouldSettleOpen(
            startedOpen: false, translationY: -215, velocityY: -244, closedHeight: 780
        ), "XCUITest 0.50->0.24 上滑位移约 215pt 应吸附展开")
        #expect(!ViewerReviewSwipe.shouldSettleOpen(
            startedOpen: false, translationY: -40, velocityY: -120, closedHeight: 780
        ), "小幅慢速拖动松手应收回去看大图")
        #expect(ViewerReviewSwipe.shouldSettleOpen(
            startedOpen: false, translationY: -80, velocityY: -700, closedHeight: 780
        ), "短距离快速上拂应靠速度展开")
        #expect(!ViewerReviewSwipe.shouldSettleOpen(
            startedOpen: true, translationY: 220, velocityY: 0, closedHeight: 780
        ), "展开态下拉超过阈值应收起面板回大图")
        #expect(ViewerReviewSwipe.shouldSettleOpen(
            startedOpen: true, translationY: 60, velocityY: 120, closedHeight: 780
        ), "展开态轻微下拉松手应回弹保持展开")
        #expect(!ViewerReviewSwipe.shouldSettleOpen(
            startedOpen: true, translationY: 80, velocityY: 900, closedHeight: 780
        ), "展开态快速下甩应收起面板")
    }
}
