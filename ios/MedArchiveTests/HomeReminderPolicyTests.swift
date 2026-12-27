import Testing
@testable import MedArchive

struct HomeReminderPolicyTests {
    @Test func bannerShowsInitiallyAndDismissesCurrentBatchOnly() {
        #expect(!HomeReminderPolicy.shouldShowInboxReminder(inboxCount: 0, dismissedAtCount: nil))
        #expect(HomeReminderPolicy.shouldShowInboxReminder(inboxCount: 3, dismissedAtCount: nil))
        #expect(!HomeReminderPolicy.shouldShowInboxReminder(inboxCount: 3, dismissedAtCount: 3))
        #expect(!HomeReminderPolicy.shouldShowInboxReminder(inboxCount: 1, dismissedAtCount: 3))
        #expect(HomeReminderPolicy.shouldShowInboxReminder(inboxCount: 4, dismissedAtCount: 3))
    }
}
