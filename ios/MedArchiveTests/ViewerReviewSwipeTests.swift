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
