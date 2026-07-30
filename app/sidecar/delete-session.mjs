// Sidecar: delete one session from Claude Code's store.
//
// Irreversible, and the only genuinely destructive thing this app does — the transcript is gone
// from disk afterwards, not archived. The confirmation lives in Swift, where the press happens;
// this end just does what it is told and reports whether it worked.
import { deleteSession } from '@anthropic-ai/claude-agent-sdk'

const input = JSON.parse(
  await new Promise((resolve) => {
    let buf = ''
    process.stdin.on('data', (d) => (buf += d))
    process.stdin.on('end', () => resolve(buf || '{}'))
  }),
)

if (!input.sessionId) {
  process.stderr.write('need sessionId')
  process.exit(1)
}

try {
  await deleteSession(input.sessionId)
  process.stdout.write(JSON.stringify({ deleted: input.sessionId }))
} catch (err) {
  process.stderr.write(String(err?.message ?? err))
  process.exit(1)
}
