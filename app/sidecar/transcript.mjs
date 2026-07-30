// Sidecar: the full message history of one session, flattened for reading.
//
// Separate from sessions.mjs, which reads EVERY session to build previews. This reads one and
// returns its whole conversation, because the chat page shows a transcript rather than a list.
//
// Needs no auth — the session store is local. The session id arrives on stdin as JSON so a long
// id cannot collide with argument parsing.
import { getSessionMessages } from '@anthropic-ai/claude-agent-sdk'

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

/// One turn, as the couch wants to read it: who spoke, and what they said in prose.
///
/// Tool calls are summarised to a name and a target — not dropped, not dumped. Dropping them
/// produces a transcript where the agent goes silent for a minute and then announces a result;
/// dumping their arguments produces a wall nobody reads at ten feet. The live run card already
/// makes this same call.
function flatten(msgs) {
  const out = []
  for (const m of msgs) {
    const blocks = m.message?.content
    if (!Array.isArray(blocks)) {
      // A plain string body — user messages often arrive this way.
      if (typeof m.message?.content === 'string' && m.message.content.trim()) {
        out.push({ role: m.type, text: m.message.content.trim(), tools: [] })
      }
      continue
    }
    // A message that is ONLY tool results is the output of calls already listed. It is the
    // noisiest thing in a transcript and says nothing the following prose does not.
    if (blocks.length > 0 && blocks.every(b => b.type === 'tool_result')) continue
    const text = blocks.filter(b => b.type === 'text').map(b => b.text).join('\n').trim()
    const tools = blocks.filter(b => b.type === 'tool_use').map(b => summarize(b.name, b.input))
    if (text || tools.length) out.push({ role: m.type, text, tools })
  }
  return out
}

/// Strip anything credential-shaped.
///
/// Not hypothetical: the first run of this sidecar rendered
/// `Bash · curl -H "Authorization: Bearer fybCFJ7BQv14PRtEAsfB1KDM"` — the screen-control
/// token, straight out of the transcript and onto a television. Every agent screen action is a
/// curl carrying that header, so this is the common case rather than an edge one.
function redact(s) {
  return String(s)
    .replace(/Bearer\s+[A-Za-z0-9._-]+/g, 'Bearer ***')
    .replace(/\b(xox[bpeas]-|xapp-|lin_api_|ghp_|sk-)[A-Za-z0-9._-]+/g, '$1***')
}

/// Our own control API, said in words.
///
/// `curl -s -H "Authorization: …" http://127.0.0.1:58516/click` tells a reader nothing except
/// that something happened. The route is the only part that carries meaning.
function screenCall(cmd) {
  const m = /127\.0\.0\.1:\d+\/(\w+)/.exec(cmd)
  if (!m) return null
  const route = m[1]
  const label = { targets: 'read the screen', text: 'read the text', click: 'clicked',
                  type: 'typed', key: 'pressed a key', scroll: 'scrolled',
                  activate: 'switched app', state: 'checked the screen',
                  screenshot: 'took a screenshot' }[route] ?? route
  return `Screen · ${label}`
}

function summarize(name, input) {
  const i = input ?? {}
  const home = process.env.HOME ?? ''
  const tail = (p) => String(p ?? '').replace(home, '~').split('/').slice(-2).join('/')
  switch (name) {
    case 'Bash': {
      const cmd = String(i.command ?? '')
      return screenCall(cmd) ?? `Bash · ${redact(cmd).slice(0, 60)}`
    }
    case 'Read': case 'Edit': case 'Write': case 'MultiEdit':
      return `${name} · ${tail(i.file_path ?? i.path)}`
    case 'Grep': return `Grep · ${i.pattern ?? ''}`
    case 'Glob': return `Glob · ${i.pattern ?? ''}`
    case 'TodoWrite': return `TodoWrite · ${(i.todos ?? []).length} items`
    case 'WebFetch': case 'WebSearch': return `${name} · ${i.url ?? i.query ?? ''}`
    default: return name
  }
}

try {
  const msgs = await getSessionMessages(input.sessionId)
  const turns = flatten(msgs)
  // Capped from the FRONT: a long session's recent turns are the ones worth reading, and the
  // page opens at the bottom anyway.
  const limit = input.limit ?? 120
  process.stdout.write(JSON.stringify({
    sessionId: input.sessionId,
    total: turns.length,
    turns: turns.slice(-limit),
  }))
} catch (err) {
  process.stderr.write(String(err?.message ?? err))
  process.exit(1)
}
