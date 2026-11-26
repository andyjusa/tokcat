import DataSource
import Testing

@testable import Model

@Suite struct AntigravityPlanTests {
    @Test func selectsAutomaticAndPinnedAntigravityQuotas() {
        let quota = AgentUsagePayload(generatedAt: "", agents: [
            .init(clientId: "codex", source: "oauth", updatedAt: "", windows: [
                .init(label: "Session", usedPercent: 50, remainingPercent: 50),
            ]),
            .init(clientId: "antigravity", source: "cli", updatedAt: "", windows: [
                .init(label: "Gemini Session", usedPercent: 82, remainingPercent: 18),
                .init(label: "Gemini Weekly", usedPercent: 35, remainingPercent: 65),
            ]),
        ])

        #expect(PlanLogic.computeTrayTitle(
            mode: .planPercent, stats: nil, agentUsage: quota) == "⚠ Antigravity 82%")
        #expect(PlanLogic.computeTrayTitle(
            mode: .planPercent, stats: nil, agentUsage: quota,
            plan: .init(provider: .antigravity, window: "Gemini Weekly", displayMode: .left))
            == "Antigravity 65% left")
        #expect(PlanLogic.computeTrayTitle(
            mode: .planPercent, stats: nil, agentUsage: quota,
            plan: .init(provider: .antigravity, window: "Unavailable", displayMode: .left))
            == "⚠ Antigravity 18% left")
    }
}
