// sdk-probe — settle the last two unknowns before building.
//
//   1. AUTH: does the SDK work with the user's existing `claude login`,
//      with no ANTHROPIC_API_KEY and no CLAUDE_CODE_OAUTH_TOKEN?
//   2. EVENTS: what does the stream actually look like, and is the
//      permission request rich enough to render an approval card?
//
// Nothing executes: canUseTool logs the request and DENIES every tool.

import { query, listSessions } from '@anthropic-ai/claude-agent-sdk'

const PROJECT = '/Users/noahsolomon/web-app'
const seen = new Set()

const line = (s = '') => console.log(s)
const head = (s) => { line(); line('== ' + s + ' ==') }

// Guard: the auth finding is only meaningful if these are genuinely unset.
head('AUTH PRECONDITIONS')
for (const k of ['ANTHROPIC_API_KEY', 'CLAUDE_CODE_OAUTH_TOKEN']) {
  line(`${k.padEnd(24)}: ${process.env[k] ? 'SET (invalidates this test!)' : 'unset'}`)
}

head('SESSION ENUMERATION')
try {
  const sessions = await listSessions({ limit: 8 })
  line(`listSessions() returned ${sessions.length}`)
  for (const s of sessions.slice(0, 8)) {
    const when = new Date(s.lastModified).toISOString().replace('T', ' ').slice(0, 16)
    line(`  ${s.sessionId.slice(0, 8)}  ${when}  ${String(s.summary).slice(0, 58)}`)
  }
  // This conversation is running in the DESKTOP app. If its id shows up here,
  // desktop sessions are visible to the SDK — the resume story is confirmed.
  const DESKTOP_SESSION = '21057f2e-0b4f-41cc-ba34-9c7d0759096b'
  const found = sessions.some((s) => s.sessionId === DESKTOP_SESSION)
  line()
  line(`desktop-app session visible to SDK: ${found ? 'YES' : 'no (may be outside limit/scope)'}`)
} catch (err) {
  line(`listSessions() FAILED: ${err.message}`)
}

head('LIVE QUERY (all tools denied)')
line('prompt: asks for a Bash tool call, which we deny. Nothing runs.')
line()

let permissionRequests = 0
let sawResult = false

try {
  const q = query({
    prompt: 'Run the shell command `echo hello` using the Bash tool. Just do it, no preamble.',
    options: {
      cwd: PROJECT,
      maxTurns: 2,
      canUseTool: async (toolName, input, opts) => {
        permissionRequests++
        head(`PERMISSION REQUEST #${permissionRequests}`)
        line(`toolName    : ${toolName}`)
        line(`input       : ${JSON.stringify(input)}`)
        line(`suggestions : ${JSON.stringify(opts?.suggestions ?? null)}`)
        line(`other opts  : ${Object.keys(opts || {}).join(', ')}`)
        line('--> DENYING (probe never executes anything)')
        return { behavior: 'deny', message: 'sdk-probe: denied by design' }
      },
    },
  })

  for await (const msg of q) {
    const tag = msg.subtype ? `${msg.type}/${msg.subtype}` : msg.type
    if (!seen.has(tag)) {
      seen.add(tag)
      head(`FIRST "${tag}"`)
      const json = JSON.stringify(msg, null, 2)
      line(json.length > 1600 ? json.slice(0, 1600) + '\n  …truncated' : json)
    } else {
      line(`  (repeat) ${tag}`)
    }
    if (msg.type === 'result') sawResult = true
  }
} catch (err) {
  head('QUERY FAILED')
  line(err?.message ?? String(err))
  if (/login|auth|api.?key|credential/i.test(err?.message ?? '')) {
    line()
    line('>>> This looks like an AUTH failure. The SDK did NOT pick up the local')
    line('    login — which means hosting would need the user\'s own `claude`')
    line('    binary spawned directly, losing canUseTool.')
  }
}

head('SUMMARY')
line(`event types seen    : ${[...seen].join(', ') || '(none)'}`)
line(`permission requests : ${permissionRequests}`)
line(`reached result      : ${sawResult}`)
line()
line(permissionRequests > 0
  ? 'canUseTool FIRES -> approval cards are viable as designed.'
  : 'canUseTool never fired -> check whether the model actually attempted a tool.')
