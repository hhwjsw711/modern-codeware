import Foundation

/// Terms fed to `AnalysisContext.contextualStrings` to bias transcription.
///
/// This is the cheapest quality lever available: a general model has no reason to
/// guess "media_metadata" or "Dimi" over the common English words they sound like.
/// Biasing costs nothing at runtime and is the difference between a transcript you
/// can send to an agent and one you have to retype.
enum Vocabulary {
    /// Domain terms this app talks about constantly.
    static let baseline: [String] = [
        // people and org
        "fal", "fal.ai", "Dimi", "Alex", "Matthew", "Noah",
        // the tools in play
        "Claude", "Claude Code", "Codex", "Slack", "GitHub", "Grafana",
        "Opus", "Sonnet", "Haiku", "Xbox", "Wispr Flow",
        // stack
        "TypeScript", "Next.js", "Drizzle", "tRPC", "Zod", "Hono", "Turborepo",
        "Vitest", "Playwright", "PostHog", "WorkOS", "Postgres", "pgvector",
        "SwiftUI", "Swift", "MLX", "ONNX",
        // things that come up in these repos
        "media_metadata", "catalog webhook", "backfill", "curation",
        "enrich-only", "monorepo", "worktree", "PR", "CI", "diff",
        "ErrorPage", "error boundary", "migration",
    ]

    /// Baseline plus whatever projects actually exist locally, so repo and branch
    /// names bias correctly without being hardcoded.
    static func terms(projects: [String]) -> [String] {
        var out = baseline
        for p in projects where !p.isEmpty && p != "/" {
            out.append(p)
            // "backfill-c-curation" also as spoken words, since a slug is read
            // aloud as its parts.
            let spoken = p.replacingOccurrences(of: "-", with: " ")
                          .replacingOccurrences(of: "_", with: " ")
            if spoken != p { out.append(spoken) }
        }
        return Array(Set(out))
    }
}
