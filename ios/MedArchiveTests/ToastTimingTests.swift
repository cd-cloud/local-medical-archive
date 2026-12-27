import Testing
@testable import MedArchive

struct ToastTimingTests {
    @Test func defaultDurationsAreShorterThanLegacyAndMonotonic() {
        let short = ToastTiming.duration(for: String(repeating: "事", count: 6))
        let medium = ToastTiming.duration(for: String(repeating: "事", count: 20))
        let long = ToastTiming.duration(for: String(repeating: "事", count: 50))
        #expect(short == 2.0)
        #expect(medium == 3.0)
        #expect(long == 4.0)
        #expect(ToastTiming.duration(for: String(repeating: "a", count: 16)) == 2.0)
        #expect(ToastTiming.duration(for: String(repeating: "a", count: 17)) == 3.0)
        #expect(ToastTiming.duration(for: String(repeating: "a", count: 40)) == 3.0)
        #expect(ToastTiming.duration(for: String(repeating: "a", count: 41)) == 4.0)
        #expect(short < medium && medium < long)
    }
}
