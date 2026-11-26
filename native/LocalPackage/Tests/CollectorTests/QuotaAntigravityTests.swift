import Foundation
import Testing

@testable import Collector

@Suite struct QuotaAntigravityTests {
    @Test func mapsUsageReportIntoWindowsWithResetTimes() throws {
        let now = try #require(QuotaDates.parse("2026-11-26T12:30:00Z"))
        let snapshot = try AntigravityQuotaProvider.parseUsageReport(Data("""
            {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[
                {"id":"gemini-weekly","remaining_fraction":0.875,"window":"weekly",
                 "reset_time":"2026-12-03T12:30:00Z"},
                {"id":"gemini-5h","remaining_fraction":0,"window":"5h",
                 "reset_time":"2026-11-26T13:00:00Z"}]},
              {"name":"Claude and GPT models","buckets":[
                {"id":"3p-weekly","remaining_fraction":1,"window":"weekly",
                 "reset_time":"1970-01-01T00:00:00Z"},
                {"id":"3p-5h","remaining_fraction":0.1,"window":"5h","disabled":true},
                {"id":"unknown","window":"5h","reset_time":"2026-11-26T13:00:00Z"},
                {"id":"out-of-range","remaining_fraction":1.2,"window":"5h"}]},
              {"display_name":"Preview Models","buckets":[
                {"bucket_id":"preview","remaining_fraction":0.5,"display_name":"Daily limit"}]}
            ]}}}
            """.utf8), now: now)

        #expect(snapshot.clientId == "antigravity")
        #expect(snapshot.source == "cli")
        #expect(snapshot.error == nil)
        #expect(snapshot.updatedAt == "2026-11-26T12:30:00.000Z")
        #expect(snapshot.windows.map(\.label) == [
            "Gemini Weekly", "Gemini Session", "Claude/GPT Weekly", "Preview Models Daily limit",
        ])
        #expect(snapshot.windows.map(\.remainingPercent) == [87.5, 0, 100, 50])
        #expect(snapshot.windows.map(\.usedPercent) == [12.5, 100, 0, 50])
        #expect(snapshot.windows.map(\.resetText) == ["Resets in 7d", "Resets in 30m", nil, nil])
        #expect(snapshot.windows.first?.resetsAt == "2026-12-03T12:30:00.000Z")
    }

    @Test(arguments: [
        "{}", #"{"status":"ERROR","command":{"name":"usage","data":{"groups":[]}}}"#,
        #"{"status":"SUCCESS","command":{"name":"other","data":{"groups":[]}}}"#,
        #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#,
    ])
    func rejectsUnusableReports(_ report: String) {
        #expect(throws: QuotaError.self) {
            try AntigravityQuotaProvider.parseUsageReport(Data(report.utf8), now: Date())
        }
    }

    @Test(arguments: [
        ("1.1.10", false), ("1.1.11\n", true), ("v1.5.18", true),
        ("2.0.0", true), ("1.1..11", false), ("unknown", false),
    ])
    func onlyEnablesSupportedVersions(_ version: String, _ supported: Bool) {
        #expect(AntigravityQuotaProvider.supportsUsageReport(version) == supported)
    }
}
