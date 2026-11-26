import DataSource
import Foundation

enum AntigravityQuotaProvider {
    private static let minimumVersion = [1, 1, 11]

    static func fetch() -> AgentUsageSnapshot? {
        let files = FileManager.default
        let environment = ProcessInfo.processInfo.environment
        let searchPaths = [files.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path]
            + (environment["PATH"] ?? "").components(separatedBy: ":")
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        let executable = searchPaths.lazy.filter { $0.hasPrefix("/") }
            .map { joinPath($0, "agy") }
            .first { isFile($0) && files.isExecutableFile(atPath: $0) }
        guard let executable else { return nil }

        do {
            return try fetch(executable: executable, environment: environment)
        } catch {
            return AgentUsageSnapshot(
                clientId: "antigravity", source: "cli",
                updatedAt: QuotaDates.rfc3339Millis(Date()),
                error: (error as? QuotaError)?.message ?? "Could not start Antigravity quota refresh.")
        }
    }

    private static func fetch(
        executable: String, environment: [String: String]
    ) throws -> AgentUsageSnapshot {
        let files = FileManager.default
        let workspace = files.temporaryDirectory.appendingPathComponent("tokcat-agy-\(UUID())")
        try files.createDirectory(
            at: workspace, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: workspace) }

        // Run the report outside any project. Keep background refreshes from
        // launching a browser if the CLI's saved login has expired.
        let noBrowser = URL(fileURLWithPath: "/usr/bin/false")
        for name in ["open", "xdg-open"] {
            try files.createSymbolicLink(at: workspace.appendingPathComponent(name), withDestinationURL: noBrowser)
        }
        var probeEnvironment = environment
        probeEnvironment["BROWSER"] = noBrowser.path
        probeEnvironment["PATH"] = workspace.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        probeEnvironment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"

        let version = outputWithTimeout(
            executable, ["--version"], timeout: subprocessTimeout,
            environment: probeEnvironment, workingDirectory: workspace)
        guard case .success(.ok(let versionData)) = version else {
            throw QuotaError("Could not check the Antigravity CLI version.")
        }
        // Older CLIs do not implement /usage in print mode.
        guard supportsUsageReport(String(decoding: versionData, as: UTF8.self)) else {
            throw QuotaError("Update the Antigravity CLI to 1.1.11 or later for quota.")
        }

        let report = outputWithTimeout(
            executable, ["-p", "/usage", "--output-format", "json"], timeout: 20,
            environment: probeEnvironment, workingDirectory: workspace)
        switch report {
        case .success(.ok(let data)):
            return try parseUsageReport(data, now: Date())
        case .success(.timedOut):
            throw QuotaError("Antigravity quota refresh timed out.")
        case .success(.failed):
            throw QuotaError("Antigravity quota is unavailable. Run agy to check your sign-in.")
        case .failure:
            throw QuotaError("Could not start the Antigravity CLI.")
        }
    }

    static func supportsUsageReport(_ version: String) -> Bool {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let unprefixed = trimmed.hasPrefix("v") ? trimmed.dropFirst() : trimmed[...]
        let core = unprefixed.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        return parts.count == 3 && numbers.count == 3 && !numbers.lexicographicallyPrecedes(minimumVersion)
    }

    static func parseUsageReport(_ data: Data, now: Date) throws -> AgentUsageSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let report = try? decoder.decode(UsageReport.self, from: data),
              report.status == "SUCCESS", report.command.name == "usage"
        else {
            throw QuotaError("Antigravity quota is unavailable. Run agy to check your sign-in.")
        }

        var windows: [UsageWindow] = []
        var seenBuckets = Set<String>()
        var seenLabels = Set<String>()
        for group in report.command.data.groups {
            for bucket in group.buckets {
                guard bucket.disabled != true, let fraction = bucket.remainingFraction?.value,
                      (0...1).contains(fraction),
                      let id = firstNonEmpty([bucket.bucketId, bucket.id]),
                      seenBuckets.insert(id).inserted
                else { continue }

                let title = windowTitle(for: bucket, in: group, id: id)
                // Labels also serve as the row identifiers and menu bar selections.
                let label = seenLabels.insert(title).inserted ? title : "\(title) (\(id))"
                let reset = bucket.resetTime.flatMap(QuotaDates.parse)
                    .flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                let remaining = fraction * 100
                windows.append(UsageWindow(
                    label: label, usedPercent: 100 - remaining, remainingPercent: remaining,
                    resetsAt: reset.map(QuotaDates.rfc3339Millis),
                    resetText: reset.map { quotaResetText(reset: $0, now: now) }))
            }
        }
        guard !windows.isEmpty else {
            throw QuotaError("Antigravity did not report any quota limits.")
        }
        return AgentUsageSnapshot(
            clientId: "antigravity", source: "cli",
            updatedAt: QuotaDates.rfc3339Millis(now), windows: windows)
    }

    private static func windowTitle(
        for bucket: UsageReport.Bucket, in group: UsageReport.Group, id: String
    ) -> String {
        switch id {
        case "gemini-5h": return "Gemini Session"
        case "gemini-weekly": return "Gemini Weekly"
        case "3p-5h": return "Claude/GPT Session"
        case "3p-weekly": return "Claude/GPT Weekly"
        default: break
        }

        let cadence: String
        switch bucket.window {
        case "5h": cadence = "Session"
        case "weekly": cadence = "Weekly"
        default: cadence = firstNonEmpty([bucket.displayName, bucket.name, bucket.window]) ?? id
        }
        guard let family = firstNonEmpty([group.displayName, group.name]) else { return cadence }
        return "\(family) \(cadence)"
    }

    private struct UsageReport: Decodable {
        let status: String
        let command: Command

        struct Command: Decodable {
            let name: String
            let data: Payload
        }

        struct Payload: Decodable {
            let groups: [Group]
        }

        struct Group: Decodable {
            let name: String?
            let displayName: String?
            let buckets: [Bucket]
        }

        struct Bucket: Decodable {
            let id: String?
            let bucketId: String?
            let name: String?
            let displayName: String?
            let window: String?
            let remainingFraction: LenientDouble?
            let resetTime: String?
            let disabled: Bool?
        }
    }
}
