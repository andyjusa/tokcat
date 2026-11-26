import DataSource
import Foundation
import Testing

@testable import Collector

// Antigravity (desktop + CLI): transcript.jsonl parser, log-root enumeration,
// and live tailer support.

private func agyTempDir(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent(
            "tokcat-antigravity-\(name)-\(ProcessInfo.processInfo.processIdentifier)-\(nowMs())-\(UInt32.random(in: 0..<UInt32.max))"
        )
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@discardableResult
private func writeAntigravityConversation(
    home: URL,
    conversationId: String = "conv-001",
    lines: [String],
    fullLines: [String]? = nil,
    scratchFiles: [String: String] = [:]
) throws -> String {
    let convDir = home.appendingPathComponent("brain").appendingPathComponent(conversationId)
    let logsDir = convDir.appendingPathComponent(".system_generated").appendingPathComponent("logs")
    try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    let path = logsDir.appendingPathComponent("transcript.jsonl").path
    try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    if let fullLines {
        let fullPath = logsDir.appendingPathComponent("transcript_full.jsonl").path
        try fullLines.joined(separator: "\n").write(
            toFile: fullPath, atomically: true, encoding: .utf8)
    }
    if !scratchFiles.isEmpty {
        let scratchDir = convDir.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        for (name, body) in scratchFiles {
            try body.write(
                toFile: scratchDir.appendingPathComponent(name).path,
                atomically: true, encoding: .utf8)
        }
    }
    return path
}

private func agyPlannerLine(
    stepIndex: Int64 = 1,
    model: String = "gemini-4-neon-high",
    createdAt: String = "2026-11-26T07:29:13Z",
    input: Int64 = 3432,
    output: Int64 = 317,
    cacheRead: Int64 = 14748,
    cacheWrite: Int64? = nil,
    status: String = "DONE"
) -> String {
    let cw = cacheWrite.map { #","cache_write_tokens":\#($0)"# } ?? ""
    return """
        {"step_index":\(stepIndex),"source":"MODEL","type":"PLANNER_RESPONSE",\
        "status":"\(status)","created_at":"\(createdAt)","model":"\(model)",\
        "input_tokens":\(input),"cache_read_tokens":\(cacheRead),\
        "output_tokens":\(output)\(cw)}
        """
}

@Suite struct AntigravityParserTests {
    @Test func parsesPlannerResponsesAndSkipsOtherSteps() throws {
        let home = try agyTempDir("basic")
        defer { try? FileManager.default.removeItem(at: home) }
        let path = try writeAntigravityConversation(
            home: home,
            conversationId: "b12b3954-e053-4913-a48b-5a9f0463233f",
            lines: [
                #"{"step_index":0,"source":"USER","type":"USER_INPUT","status":"DONE","created_at":"2026-11-26T07:29:10Z","content":"hello"}"#,
                agyPlannerLine(stepIndex: 1, input: 14747, output: 196, cacheRead: 0),
                #"{"step_index":2,"source":"SYSTEM","type":"GENERIC","status":"DONE","created_at":"2026-11-26T07:29:18Z"}"#,
                agyPlannerLine(
                    stepIndex: 4, model: "claude-sonnet-4-6",
                    createdAt: "2026-11-26T07:29:28Z",
                    input: 3432, output: 317, cacheRead: 14748, cacheWrite: 500),
            ])

        let messages = parseAntigravityFile(path)
        #expect(messages.count == 2)

        #expect(messages[0].client == "antigravity")
        #expect(messages[0].modelId == "gemini-4-neon-high")
        #expect(messages[0].providerId == "")
        #expect(messages[0].tokens.input == 14747)
        #expect(messages[0].tokens.output == 196)
        #expect(messages[0].tokens.cacheRead == 0)
        #expect(messages[0].tokens.total == 14747 + 196)
        #expect(messages[0].dedupKey == "antigravity:b12b3954-e053-4913-a48b-5a9f0463233f:1")

        #expect(messages[1].modelId == "claude-sonnet-4-6")
        #expect(messages[1].tokens.input == 3432)
        #expect(messages[1].tokens.output == 317)
        #expect(messages[1].tokens.cacheRead == 14748)
        #expect(messages[1].tokens.cacheWrite == 500)
        #expect(messages[1].tokens.total == 3432 + 317 + 14748 + 500)
        #expect(messages[1].dedupKey == "antigravity:b12b3954-e053-4913-a48b-5a9f0463233f:4")

        // Downstream pricing infers Google vs Anthropic from the model ID.
        let priced = UsageGraph.priceMessages(messages)
        #expect(priced.count == 2)
        #expect(priced[0].providerId == "google")
        #expect(priced[0].cost > 0)
        #expect(priced[1].providerId == "anthropic")
        #expect(priced[1].cost > 0)
    }

    @Test func laterEntryReplacesDuplicateStepIndexInSameTranscript() throws {
        let home = try agyTempDir("dupstep")
        defer { try? FileManager.default.removeItem(at: home) }
        let path = try writeAntigravityConversation(
            home: home,
            conversationId: "conv-dup",
            lines: [
                agyPlannerLine(stepIndex: 1, input: 100, output: 10, cacheRead: 0, status: "RUNNING"),
                agyPlannerLine(stepIndex: 1, input: 100, output: 250, cacheRead: 50, status: "DONE"),
            ])

        let messages = parseAntigravityFile(path)
        #expect(messages.count == 1)
        #expect(messages[0].tokens.output == 250)
        #expect(messages[0].tokens.cacheRead == 50)
    }

    @Test func ignoresTranscriptFullAndScratchFiles() throws {
        let home = try agyTempDir("ignore")
        defer { try? FileManager.default.removeItem(at: home) }
        try writeAntigravityConversation(
            home: home,
            conversationId: "conv-a",
            lines: [agyPlannerLine(stepIndex: 1)],
            fullLines: [agyPlannerLine(stepIndex: 1), agyPlannerLine(stepIndex: 99)],
            scratchFiles: ["transcript.jsonl": agyPlannerLine(stepIndex: 77)])

        let files = antigravityTranscriptFiles(in: [home.path])
        #expect(files.count == 1)
        #expect(files[0].hasSuffix("/conv-a/.system_generated/logs/transcript.jsonl"))
    }

    @Test func scansExtraHomesViaEnvVar() throws {
        let home = try agyTempDir("extra")
        defer { try? FileManager.default.removeItem(at: home) }
        try writeAntigravityConversation(
            home: home,
            conversationId: "conv-env-1",
            lines: [agyPlannerLine(stepIndex: 3)])

        setenv("TOKCAT_ANTIGRAVITY_HOMES", home.path, 1)
        defer { unsetenv("TOKCAT_ANTIGRAVITY_HOMES") }

        #expect(antigravityHomes().contains(home.path))
        let keys = Set(AntigravityParser.parse(nil).compactMap(\.dedupKey))
        #expect(keys.contains("antigravity:conv-env-1:3"))
    }
}

@Suite struct AntigravityTailerTests {
    @Test func tailsTranscriptOnlyAndIgnoresFullAndScratch() async throws {
        let home = try agyTempDir("tail")
        defer { try? FileManager.default.removeItem(at: home) }
        let tsMs = nowMs()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let iso = formatter.string(from: Date(timeIntervalSince1970: Double(tsMs) / 1000.0))

        let agyHome = home.appendingPathComponent(".gemini").appendingPathComponent("antigravity")
        try writeAntigravityConversation(
            home: agyHome,
            conversationId: "conv-live",
            lines: [
                agyPlannerLine(
                    stepIndex: 1, model: "gemini-4-neon-high", createdAt: iso,
                    input: 1000, output: 200, cacheRead: 5000)
            ],
            fullLines: [
                agyPlannerLine(
                    stepIndex: 1, model: "gemini-4-neon-high", createdAt: iso,
                    input: 1000, output: 200, cacheRead: 5000)
            ],
            scratchFiles: [
                "transcript.jsonl": agyPlannerLine(
                    stepIndex: 2, model: "gemini-4-neon-high", createdAt: iso,
                    input: 9999, output: 999, cacheRead: 0)
            ])

        let tailer = UsageTailer(
            config: UsageTailerConfig(
                simulatedHome: home.path, nowMs: { tsMs }, fullScanIntervalMs: 0))
        let added = await tailer.tick()

        #expect(added == 1)
        let trace = await tailer.trace(windowSecs: 3600)
        #expect(trace.count == 1)
        #expect(trace[0].client == "antigravity")
        #expect(trace[0].agent == "main")
        #expect(trace[0].model == "gemini-4-neon-high")
        #expect(trace[0].tokens == 1000 + 200 + 5000)
    }

    @Test func dedupsRepeatedStepsInTailer() async throws {
        let home = try agyTempDir("tail-dedup")
        defer { try? FileManager.default.removeItem(at: home) }
        let tsMs = nowMs()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let iso = formatter.string(from: Date(timeIntervalSince1970: Double(tsMs) / 1000.0))

        let agyHome = home.appendingPathComponent(".gemini").appendingPathComponent("antigravity-cli")
        let path = try writeAntigravityConversation(
            home: agyHome,
            conversationId: "conv-cli",
            lines: [
                agyPlannerLine(stepIndex: 1, createdAt: iso, input: 100, output: 20, cacheRead: 0),
                agyPlannerLine(stepIndex: 1, createdAt: iso, input: 100, output: 80, cacheRead: 50),
            ])
        let size = UInt64(
            try FileManager.default.attributesOfItem(atPath: path)[.size] as! Int)

        let tailer = UsageTailer(config: UsageTailerConfig(nowMs: { tsMs }))
        let added = await tailer.readGrowth(
            path: path, client: .antigravity, start: 0, end: size, mtimeMs: tsMs)

        #expect(added == 1)
        let trace = await tailer.trace(windowSecs: 3600)
        #expect(trace.count == 1)
        #expect(trace[0].messages == 1)
        #expect(trace[0].tokens == 100 + 80 + 50)
    }
}
