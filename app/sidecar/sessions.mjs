// Sidecar: the user's Claude Code sessions, enriched with a preview.
// Needs no auth — reads the local session store directly.
//
// Cost measured on 28 sessions / 6.7k messages: ~18ms to list, ~200ms to read
// every transcript. One call is well under a perceptible delay, so there is no
// need to split this into two phases.
import { listSessions, getSessionMessages } from '@anthropic-ai/claude-agent-sdk'

/// The most recent assistant message that actually has prose. The literal last
/// message is usually a tool call with no text, which previews as empty.
function lastText(msgs) {
  for (let i = msgs.length - 1; i >= 0; i--) {
    const m = msgs[i]
    if (m.type !== 'assistant') continue
    const blocks = m.message?.content
    if (!Array.isArray(blocks)) continue
    const t = blocks.filter(b => b.type === 'text').map(b => b.text).join(' ').trim()
    if (t) return t.replace(/\s+/g, ' ')
  }
  return ''
}

function toolCount(msgs) {
  let n = 0
  for (const m of msgs)
    for (const b of (m.message?.content ?? []))
      if (b.type === 'tool_use') n++
  return n
}

try {
  const sessions = await listSessions({ limit: 60 })
  const out = await Promise.all(sessions.map(async (s) => {
    const msgs = await getSessionMessages(s.sessionId).catch(() => [])
    return {
      sessionId: s.sessionId,
      summary: s.summary ?? '',
      lastModified: s.lastModified ?? 0,
      cwd: s.cwd ?? s.projectPath ?? '',
      // Generous: the hero shows this in full and scrolls, so the cap only
      // exists to stop a pathological message bloating the JSON.
      lastText: lastText(msgs).slice(0, 4000),
      turns: msgs.length,
      tools: toolCount(msgs),
    }
  }))
  process.stdout.write(JSON.stringify(out))
} catch (err) {
  process.stderr.write(String(err?.message ?? err))
  process.exit(1)
}
