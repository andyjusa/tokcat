import DataSource
import Foundation

// Google Antigravity (Desktop app + `agy` CLI). Swift-only client: there is no
// Rust counterpart in src-tauri, so "antigravity" is deliberately absent from
// the parity rosters (scripts/parity-check.sh, tokcat-dump's default --clients).
//
// Each conversation (including subagent conversations) writes a compact JSONL
// transcript under its brain directory:
//
//   ~/.gemini/antigravity/brain/<conversation-id>/.system_generated/logs/transcript.jsonl
//   ~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript.jsonl
//
// Sibling `transcript_full.jsonl` mirrors the same steps without field
// truncation and must not be parsed alongside `transcript.jsonl`.
//
// Only `type == "PLANNER_RESPONSE"` lines carry token usage, and each record
// reports per-call counts (never cumulative). `input_tokens` is fresh
// non-cached input (additive with `cache_read_tokens`), so fields are used
// as-is without subtracting cache reads.

enum AntigravityParser: UsageParser {
    static let clientName = "antigravity"

    static func parse(_ cache: UsageCache?) -> [UsageMessage] {
        let files = antigravityTranscriptFiles(in: antigravityHomes())
        // Every transcript file is self-contained, so per-file parsing is pure
        // and cacheable; parseFilesInOrder preserves sorted order for
        // deterministic first-wins dedup.
        return parseFilesInOrder(files, cache: cache, parseAntigravityFile)
    }
}

/// Antigravity's data roots: desktop (`~/.gemini/antigravity`) and CLI
/// (`~/.gemini/antigravity-cli`), plus optional colon-separated extra roots
/// via `TOKCAT_ANTIGRAVITY_HOMES` (matching `TOKCAT_CODEX_HOMES` and
/// `TOKCAT_ASIDE_HOMES`).
func antigravityHomes() -> [String] {
    let env = ProcessInfo.processInfo.environment
    var homes: [String] = []
    if let home = homeDir() {
        let gemini = joinPath(home, ".gemini")
        homes.append(joinPath(gemini, "antigravity"))
        homes.append(joinPath(gemini, "antigravity-cli"))
    }
    if let extra = env["TOKCAT_ANTIGRAVITY_HOMES"] {
        homes.append(
            contentsOf: extra.split(separator: ":", omittingEmptySubsequences: true)
                .map { rustTrim(String($0)) }
                .filter { !$0.isEmpty })
    }
    return homes
}

/// Per-conversation log directories (`<home>/brain/<id>/.system_generated/logs`)
/// across the given Antigravity homes. Rooting at `.system_generated/logs`
/// avoids walking sibling artifacts, scratch files, and step dumps.
func antigravityLogRoots() -> [String] {
    antigravityLogRoots(in: antigravityHomes())
}

func antigravityLogRoots(in homes: [String]) -> [String] {
    var roots: [String] = []
    var seen = Set<String>()
    for home in homes {
        let brain = joinPath(home, "brain")
        for entry in scanDirectory(brain) where entry.isDir {
            let logs = joinPath(
                joinPath(joinPath(brain, entry.name), ".system_generated"),
                "logs")
            guard seen.insert(logs).inserted else { continue }
            if isDirectory(logs) { roots.append(logs) }
        }
    }
    return roots.sorted(by: pathComponentsLess)
}

func antigravityTranscriptFiles(in homes: [String]) -> [String] {
    antigravityLogRoots(in: homes)
        .map { joinPath($0, "transcript.jsonl") }
        .filter(isFile)
}

/// Extract `<conversation-id>` from
/// `.../brain/<conversation-id>/.system_generated/logs/transcript.jsonl`.
func antigravityConversationId(_ path: String) -> String? {
    let parts = path.split(separator: "/", omittingEmptySubsequences: true)
    guard parts.count >= 4,
          parts[parts.count - 1] == "transcript.jsonl",
          parts[parts.count - 2] == "logs",
          parts[parts.count - 3] == ".system_generated"
    else { return nil }
    let convId = String(parts[parts.count - 4])
    return convId.isEmpty ? nil : convId
}

@Sendable func parseAntigravityFile(_ path: String) -> [UsageMessage] {
    guard let data = FileManager.default.contents(atPath: path) else { return [] }
    let fallbackTs = fileModifiedTimestampMs(path)
    let conversationId = antigravityConversationId(path)
    var out: [UsageMessage] = []
    var indexByStep: [Int64: Int] = [:]

    forEachJSONLLine(data) { line in
        guard let value = parseTrimmedJSONLine(line) else { return }
        guard value["type"]?.asString == "PLANNER_RESPONSE" else { return }

        let tokens = TokenBreakdown(
            input: max(i64Value(value["input_tokens"]) ?? 0, 0),
            output: max(i64Value(value["output_tokens"]) ?? 0, 0),
            cacheRead: max(i64Value(value["cache_read_tokens"]) ?? 0, 0),
            cacheWrite: max(i64Value(value["cache_write_tokens"]) ?? 0, 0))
        if tokens.total <= 0 { return }

        let model = stringValue(value["model"]) ?? "unknown"
        let ts = timestampMsFromValue(value["created_at"] ?? value["timestamp"]) ?? fallbackTs

        // Leave providerId empty so collectMessages infers it from the model
        // name (Antigravity routes Gemini, Claude, and other model families).
        var msg = UsageMessage(
            client: "antigravity", modelId: model, providerId: "",
            timestampMs: ts, tokens: tokens, cost: 0.0)

        if let stepIndex = i64Value(value["step_index"]) {
            if let conversationId {
                msg.dedupKey = "antigravity:\(conversationId):\(stepIndex)"
            }
            // If a step is logged more than once in the same transcript, keep
            // the latest record (e.g. final DONE token counts).
            if let existing = indexByStep[stepIndex] {
                out[existing] = msg
                return
            }
            indexByStep[stepIndex] = out.count
        }
        out.append(msg)
    }
    return out
}
