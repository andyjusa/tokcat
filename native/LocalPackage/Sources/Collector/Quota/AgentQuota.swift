import DataSource
import Foundation

// Providers run concurrently. A provider without a configured source is
// omitted from the payload, while a failed fetch returns an error snapshot.
public enum AgentQuota {
    public static func run() async -> AgentUsagePayload {
        let generatedAt = QuotaDates.rfc3339Millis(Date())

        async let codex: AgentUsageSnapshot? = CodexQuotaProvider.isConfigured
            ? CodexQuotaProvider.fetch() : nil
        async let claude: AgentUsageSnapshot? = ClaudeQuotaProvider.isConfigured
            ? ClaudeQuotaProvider.fetch() : nil
        async let grok: AgentUsageSnapshot? = GrokQuotaProvider.isConfigured
            ? GrokQuotaProvider.fetch() : nil
        async let cursor: AgentUsageSnapshot? = CursorQuotaProvider.isConfigured
            ? CursorQuotaProvider.fetch() : nil
        async let antigravity = AntigravityQuotaProvider.fetch()

        let agents = await [codex, claude, grok, cursor, antigravity].compactMap { $0 }
        return AgentUsagePayload(generatedAt: generatedAt, agents: agents)
    }
}
