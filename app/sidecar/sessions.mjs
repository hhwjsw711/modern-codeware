// One-shot sidecar: print the user's Claude Code sessions as JSON.
// Needs no auth — listSessions() reads the local session store directly.
import { listSessions } from '@anthropic-ai/claude-agent-sdk'

try {
  const sessions = await listSessions({ limit: 40 })
  process.stdout.write(JSON.stringify(sessions.map(s => ({
    sessionId: s.sessionId,
    summary: s.summary ?? '',
    lastModified: s.lastModified ?? 0,
    cwd: s.cwd ?? s.projectPath ?? '',
  }))))
} catch (err) {
  process.stderr.write(String(err?.message ?? err))
  process.exit(1)
}
