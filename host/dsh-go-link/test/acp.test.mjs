// The phone as the cockpit: ACP sessions run by the daemon, driven over the link's RPC frames,
// against a scripted agent (fixtures/fake-acp-agent.mjs).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import { link, tmpDir, lineClient, connect, quietLog, waitFor } from './support.mjs'

const FAKE = path.resolve(path.dirname(new URL(import.meta.url).pathname), 'fixtures/fake-acp-agent.mjs')

async function setup (t, { env = {} } = {}) {
  const dir = tmpDir()
  fs.writeFileSync(path.join(dir, 'agents.json'), JSON.stringify({
    fake: { name: 'Fake Agent', command: [process.execPath, FAKE], bypass: { mode: 'yolo' } },
    'fake-args': { name: 'Fake Args', command: [process.execPath, FAKE], bypass: { args: ['--skip'] } }
  }))
  // The agent's MCP shim (`dsh-go-link mcp --bind`) finds this daemon through the environment.
  const before = { ...process.env }
  // The shim must not start a daemon of its own once this one is closed (it would outlive the test).
  Object.assign(process.env, { DSH_GO_LINK_HOME: dir, DSH_GO_LINK_NO_AUTOSTART: '1', ...env })
  const d = new link.Daemon({ dir, log: quietLog, hostName: 'dev-box' })
  assert.equal(await d.start(), true)
  const phone = await attach(d)
  t.after(async () => {
    phone.sock.destroy()
    await d.close()
    for (const k of Object.keys(process.env)) if (!(k in before)) delete process.env[k]
    Object.assign(process.env, before)
  })
  return { d, dir, phone }
}

async function attach (d) {
  const c = lineClient(await connect({ port: d.port }))
  c.send({ dshGoLink: 1, token: d.token, phone: { id: 'p', name: 'Pixel' }, mcp: { tools: [{ name: 'screen' }], instructions: 'x' } })
  c.hello = await c.next()
  let id = 0
  c.call = async (method, params = {}) => {
    const mine = ++id
    c.send({ t: 'call', id: mine, method, params })
    const r = await c.until((f) => f.t === 'result' && f.id === mine)
    if (r.error) throw Object.assign(new Error(r.error.message), { code: r.error.code })
    return r.result
  }
  c.event = (pred, ms) => c.until((f) => f.t === 'event' && pred(f), ms)
  c.sessionEvent = (id, pred, ms) => c.event((f) => f.name === 'session' && f.data.id === id && pred(f.data.event), ms).then((f) => f.data.event)
  return c
}

test('agents are listed with whether they can run here', async (t) => {
  const { phone } = await setup(t)
  const { agents } = await phone.call('agents.list')
  assert.deepEqual(agents.find((a) => a.id === 'fake'), { id: 'fake', name: 'Fake Agent', available: true, bypass: 'mode' })
  assert.equal(agents.find((a) => a.id === 'fake-args').bypass, 'restart')
  assert.deepEqual(agents.map((a) => a.id).slice(0, 5), ['claude-code', 'codex', 'antigravity', 'opencode', 'gemini'])
  assert.deepEqual(agents.slice(0, 5).map((a) => a.bypass), ['mode', 'mode', 'restart', null, null])
  assert.ok(phone.hello.caps.includes('agents.acp.v2'))
  const setup2 = await phone.call('setup.agents')
  assert.equal(setup2.agents[0].id, 'claude-code')
})

test('a session: new, prompt, streamed updates, turn end; the summary follows', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  assert.equal(session.agentName, 'Fake Agent')
  assert.equal(session.cwd, dir)
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', { id: session.id, text: 'hello' })
  const user = await phone.sessionEvent(session.id, (e) => e.kind === 'user')
  assert.equal(user.text, 'hello')
  const chunks = []
  const end = await phone.sessionEvent(session.id, (e) => {
    if (e.kind === 'update') chunks.push(e.update.content.text)
    return e.kind === 'turn_end'
  })
  assert.deepEqual(chunks, ['Hi', '!'])
  assert.equal(end.stopReason, 'end_turn')
  await phone.event((f) => f.name === 'turn_end' && f.data.id === session.id)
  const { sessions } = await phone.call('sessions.list')
  assert.equal(sessions.length, 1)
  assert.equal(sessions[0].title, 'hello')
  assert.equal(sessions[0].modes.currentModeId, 'default')
  // Busy while running; a second prompt is refused.
  await phone.call('sessions.prompt', { id: session.id, text: 'wait' })
  await assert.rejects(phone.call('sessions.prompt', { id: session.id, text: 'again' }), (e) => e.code === 'busy')
  await phone.call('sessions.cancel', { id: session.id })
  assert.equal((await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')).stopReason, 'cancelled')
})

test('permission requests reach the phone and its answer goes back to the agent', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.call('sessions.prompt', { id: session.id, text: 'tool' })
  const ask = await phone.sessionEvent(session.id, (e) => e.kind === 'permission')
  assert.equal(ask.toolCall.title, 'Edit notes.md')
  assert.deepEqual(ask.options.map((o) => o.optionId), ['allow', 'reject'])
  const summary = await phone.event((f) => f.name === 'sessions' && f.data.pending.length === 1)
  assert.deepEqual(summary.data.pending, [ask.requestId])
  await phone.call('sessions.permission', { id: session.id, requestId: ask.requestId, optionId: 'allow' })
  const done = await phone.sessionEvent(session.id, (e) => e.kind === 'update' && e.update.sessionUpdate === 'tool_call_update')
  assert.equal(done.update.status, 'completed')
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  await assert.rejects(phone.call('sessions.permission', { id: session.id, requestId: ask.requestId, optionId: 'allow' }), (e) => e.code === 'stale')
})

test('the session\'s agent uses this phone\'s tools, and the phone knows which session asks', async (t) => {
  const { d, phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  // The agent starts its MCP server with the session; wait until that shim reached the daemon.
  await waitFor(() => [...d.channels.values()].some((c) => c.session && c.session.id === session.id && c.initialized))
  await phone.call('sessions.prompt', { id: session.id, text: 'phone' })
  const open = await phone.until((f) => f.t === 'open')
  assert.equal(open.origin.name, 'fake-agent')
  assert.equal(open.origin.session, session.id)
  assert.equal(open.origin.agent, 'fake')
  const call = await phone.until((f) => f.t === 'data' && f.ch === open.ch)
  const req = JSON.parse(call.line)
  assert.equal(req.params.name, 'screen')
  phone.send({ t: 'data', ch: open.ch, line: JSON.stringify({ jsonrpc: '2.0', id: req.id, result: { content: [{ type: 'text', text: 'home screen' }] } }) })
  const said = await phone.sessionEvent(session.id, (e) => e.kind === 'update' && /phone said/.test(e.update.content.text))
  assert.equal(said.update.content.text, 'phone said: home screen')
})

test('sessions outlive the daemon: history is kept and the agent resumes with session/load', async (t) => {
  const { d, dir, phone } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.call('sessions.prompt', { id: session.id, text: 'hello' })
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  phone.sock.destroy()
  await d.close()

  const d2 = new link.Daemon({ dir, log: quietLog, hostName: 'dev-box' })
  assert.equal(await d2.start(), true)
  t.after(() => d2.close())
  const p2 = await attach(d2)
  t.after(() => p2.sock.destroy())
  const { sessions } = await p2.call('sessions.list')
  assert.equal(sessions[0].status, 'stopped')
  const watched = await p2.call('sessions.watch', { id: session.id, afterSeq: 0 })
  assert.deepEqual(watched.events.map((e) => e.kind).filter((k) => k !== 'update'), ['user', 'turn_end'])
  const last = watched.events[watched.events.length - 1].seq
  const tail = await p2.call('sessions.watch', { id: session.id, afterSeq: last - 1 })
  assert.equal(tail.events.length, 1)

  await p2.call('sessions.prompt', { id: session.id, text: 'next' })
  const echo = await p2.sessionEvent(session.id, (e) => e.kind === 'update')
  // The replayed history was not appended again: the first new update is the answer.
  assert.equal(echo.update.content.text, 'echo: next')
  await p2.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  const again = await p2.call('sessions.watch', { id: session.id, afterSeq: 0 })
  assert.equal(again.events.filter((e) => e.kind === 'notice').length, 0)
})

test('an agent that crashes mid-turn, or wants a sign-in, says so in the log', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.call('sessions.prompt', { id: session.id, text: 'crash' })
  const err = await phone.sessionEvent(session.id, (e) => e.kind === 'error')
  assert.ok(['agent_exited', 'agent_gone'].includes(err.code), err.code)
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'stopped')

  process.env.FAKE_AUTH = '1'
  const { session: s2 } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  const auth = await phone.sessionEvent(s2.id, (e) => e.kind === 'error')
  assert.equal(auth.code, 'auth_required')
  delete process.env.FAKE_AUTH
})

test('modes, closing, folders, and refusals', async (t) => {
  const { phone, dir } = await setup(t)
  fs.mkdirSync(path.join(dir, 'proj'))
  fs.mkdirSync(path.join(dir, '.hidden'))
  const listing = await phone.call('fs.list', { path: dir })
  assert.deepEqual(listing.dirs, ['proj', 'sessions'])
  assert.equal(listing.parent, path.dirname(dir))
  await assert.rejects(phone.call('sessions.new', { agent: 'nope', cwd: dir }), (e) => e.code === 'agent_unavailable')
  await assert.rejects(phone.call('sessions.new', { agent: 'fake', cwd: path.join(dir, 'missing') }), (e) => e.code === 'no_folder')
  await assert.rejects(phone.call('nope.nope'), (e) => e.code === 'unknown_method')

  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: path.join(dir, 'proj') })
  await phone.call('sessions.mode', { id: session.id, modeId: 'plan' })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.modes && f.data.modes.currentModeId === 'plan')
  await phone.call('sessions.close', { id: session.id })
  await waitFor(async () => (await phone.call('sessions.list')).sessions.length === 0)
  await assert.rejects(phone.call('sessions.prompt', { id: session.id, text: 'x' }), (e) => e.code === 'closed')
})

/** The text of the agent's next message in [id]. */
const said = (phone, id) => phone.sessionEvent(id, (e) => e.kind === 'update' && e.update.sessionUpdate === 'agent_message_chunk').then((e) => e.update.content.text)

test('the environment the phone sets reaches the agent, and is never written to disk', async (t) => {
  const { d, phone, dir } = await setup(t)
  const secret = 'sk-test-' + 'x'.repeat(24)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir, env: { FAKE_VAR: secret } })
  await phone.call('sessions.prompt', { id: session.id, text: 'env' })
  // The agent answers with it reversed: the daemon logs what agents say, never what it was given.
  assert.equal(await said(phone, session.id), 'env: ' + [...secret].reverse().join(''))
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  for (const bad of [{ 'NOT-A-NAME': 'x' }, { A: 1 }, ['A=1'], 'A=1']) {
    await assert.rejects(phone.call('sessions.new', { agent: 'fake', cwd: dir, env: bad }), (e) => e.code === 'bad_env')
  }
  // A later request's environment applies when the agent next starts (here: after a restart).
  await d.session(session.id).stopProcess()
  await phone.call('sessions.prompt', { id: session.id, text: 'env', env: { FAKE_VAR: 'second' } })
  assert.equal(await said(phone, session.id), 'env: dnoces')
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  const onDisk = fs.readdirSync(path.join(dir, 'sessions')).map((f) => fs.readFileSync(path.join(dir, 'sessions', f), 'utf8')).join('\n') +
    fs.readFileSync(path.join(dir, 'agents.json'), 'utf8')
  assert.ok(!onDisk.includes(secret))
  assert.ok(!onDisk.includes('second'))
})

test('bypass with a mode: asked at creation, switched off and on, kept across a daemon restart', async (t) => {
  const { d, phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir, bypass: true })
  assert.equal(session.bypass, true)
  const ready = await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  assert.equal(ready.data.modes.currentModeId, 'yolo')
  assert.equal(ready.data.bypass, true)
  const off = await phone.call('sessions.bypass', { id: session.id, on: false })
  assert.equal(off.session.bypass, false)
  assert.equal(off.session.modes.currentModeId, 'default')
  await phone.call('sessions.mode', { id: session.id, modeId: 'plan' })
  const on = await phone.call('sessions.bypass', { id: session.id, on: true })
  assert.equal(on.session.modes.currentModeId, 'yolo')
  // Off again goes back to the mode it had before (plan), not the agent's first.
  assert.equal((await phone.call('sessions.bypass', { id: session.id, on: false })).session.modes.currentModeId, 'plan')
  await phone.call('sessions.bypass', { id: session.id, on: true })
  phone.sock.destroy()
  await d.close()

  const d2 = new link.Daemon({ dir, log: quietLog, hostName: 'dev-box' })
  assert.equal(await d2.start(), true)
  t.after(() => d2.close())
  const p2 = await attach(d2)
  t.after(() => p2.sock.destroy())
  // The agent comes back in its default mode; the daemon sets bypass again before the turn.
  await p2.call('sessions.watch', { id: session.id, afterSeq: 0 })
  await p2.call('sessions.prompt', { id: session.id, text: 'hello' })
  await p2.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  const { sessions } = await p2.call('sessions.list')
  assert.equal(sessions[0].modes.currentModeId, 'yolo')
  assert.equal(sessions[0].bypass, true)
  await assert.rejects(p2.call('sessions.bypass', { id: 'nope', on: true }), (e) => e.code === 'no_session')
})

test('bypass with arguments: the agent restarts with them between turns, never during one', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake-args', cwd: dir })
  await phone.call('sessions.prompt', { id: session.id, text: 'args' })
  assert.equal(await said(phone, session.id), 'args: ')
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  await phone.call('sessions.prompt', { id: session.id, text: 'wait' })
  await assert.rejects(phone.call('sessions.bypass', { id: session.id, on: true }), (e) => e.code === 'busy')
  await phone.call('sessions.cancel', { id: session.id })
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  await waitFor(async () => (await phone.call('sessions.list')).sessions[0].status === 'idle')
  const on = await phone.call('sessions.bypass', { id: session.id, on: true })
  assert.equal(on.session.bypass, true)
  assert.equal(on.session.status, 'stopped')
  await phone.call('sessions.prompt', { id: session.id, text: 'args' })
  assert.equal(await said(phone, session.id), 'args: --skip')
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  // No error from the restart: it happened while idle.
  const { events } = await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  assert.equal(events.filter((e) => e.kind === 'error').length, 0)
})

test('an agent without a way to skip permissions refuses bypass', async (t) => {
  const { phone, dir } = await setup(t)
  fs.writeFileSync(path.join(dir, 'agents.json'), JSON.stringify({ plain: { name: 'Plain', command: [process.execPath, FAKE] } }))
  await new Promise((resolve) => setTimeout(resolve, 3100)) // the registry is re-read every few seconds
  const { session } = await phone.call('sessions.new', { agent: 'plain', cwd: dir, bypass: true })
  assert.equal(session.bypass, false)
  await assert.rejects(phone.call('sessions.bypass', { id: session.id, on: true }), (e) => e.code === 'bypass_unsupported')
})

test('a folder\'s earlier sessions: ours open as they are (a running turn goes on), others resume with their history', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', { id: session.id, text: 'wait' })

  const history = await phone.call('sessions.history', { agent: 'fake', cwd: dir })
  assert.equal(history.listed, true)
  assert.equal(history.canLoad, true)
  // The terminal's session, and ours once (not again as the agent's s-1); the other folder's is left out.
  assert.deepEqual(history.sessions.map((x) => x.agentSessionId), ['s-1', 't-1'])
  assert.equal(history.sessions[0].session.id, session.id)
  assert.equal(history.sessions[0].session.status, 'running')
  assert.equal(history.sessions[1].session, null)
  assert.equal(history.sessions[1].title, 'From the terminal')

  // Resuming ours: the same session, still running; nothing restarted.
  const again = await phone.call('sessions.resume', { agent: 'fake', agentSessionId: 's-1', cwd: dir })
  assert.equal(again.attached, true)
  assert.equal(again.session.id, session.id)
  assert.equal(again.session.status, 'running')

  // Resuming the terminal's: a new session here, its history taken from the agent's replay.
  const resumed = await phone.call('sessions.resume', { agent: 'fake', agentSessionId: 't-1', cwd: dir, title: 'From the terminal' })
  assert.equal(resumed.attached, false)
  assert.equal(resumed.session.title, 'From the terminal')
  await phone.sessionEvent(resumed.session.id, (e) => e.kind === 'notice' && e.code === 'resumed')
  const { events } = await phone.call('sessions.watch', { id: resumed.session.id, afterSeq: 0 })
  assert.deepEqual(events.map((e) => e.kind), ['user', 'update', 'notice'])
  assert.equal(events[0].text, 'earlier question')
  assert.equal(events[1].update.content.text, 'replayed history')
  // It goes on from there; a later restart does not replay it again.
  await phone.call('sessions.prompt', { id: resumed.session.id, text: 'hello' })
  await phone.sessionEvent(resumed.session.id, (e) => e.kind === 'turn_end')

  // The first session's turn was never cut: cancelling it now ends it as cancelled.
  await phone.call('sessions.cancel', { id: session.id })
  assert.equal((await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')).stopReason, 'cancelled')
  await assert.rejects(phone.call('sessions.resume', { agent: 'fake', cwd: dir }), (e) => e.code === 'no_session')
  await assert.rejects(phone.call('sessions.history', { agent: 'fake', cwd: path.join(dir, 'missing') }), (e) => e.code === 'no_folder')
})

test('resuming on an agent that cannot load says so instead of starting over', async (t) => {
  const { phone, dir } = await setup(t, { env: { FAKE_NO_LOAD: '1' } })
  const history = await phone.call('sessions.history', { agent: 'fake', cwd: dir })
  assert.equal(history.canLoad, false)
  const { session } = await phone.call('sessions.resume', { agent: 'fake', agentSessionId: 't-1', cwd: dir })
  const err = await phone.sessionEvent(session.id, (e) => e.kind === 'error')
  assert.equal(err.code, 'resume_unsupported')
})

test('retire: a daemon asked to make way keeps running while an agent works, then stops', async (t) => {
  const { d, phone, dir } = await setup(t)
  let stopped = false
  d.onShutdown = () => { stopped = true }
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', { id: session.id, text: 'wait' })
  assert.equal(d.status().busy, 1)
  assert.deepEqual(await d.onOp('retire', {}), { busy: 1 })
  await new Promise((resolve) => setTimeout(resolve, 200))
  assert.equal(d.closed, false)
  await phone.call('sessions.cancel', { id: session.id })
  await waitFor(() => stopped)
  assert.equal(d.closed, true)
})

test('start of another version leaves a busy daemon running, asked to retire', async (t) => {
  const { d, phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', { id: session.id, text: 'wait' })
  // This daemon pretends to be an older copy than the one `start` belongs to.
  const status = d.status.bind(d)
  d.status = () => ({ ...status(), version: '0.0.1-older' })
  const info = await link.ensureDaemon(dir, { replace: true })
  assert.equal(info.pid, process.pid) // the same daemon, not a new one
  assert.equal(d.retiring, true)
  assert.equal(d.closed, false)
  // Its agent's turn was never cut: it ends when cancelled, and the daemon then makes way.
  await phone.call('sessions.cancel', { id: session.id })
  assert.equal((await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')).stopReason, 'cancelled')
  await waitFor(() => d.closed)
})

test('a session that went on in a terminal reloads from the agent when opened (not mid-turn)', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', { id: session.id, text: 'hello' })
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')

  // Its agent's own record moved on after that (someone used it in a terminal).
  process.env.FAKE_S1_UPDATED = new Date(Date.now() + 60 * 60 * 1000).toISOString()
  const history = await phone.call('sessions.history', { agent: 'fake', cwd: dir })
  const ours = history.sessions.find((x) => x.agentSessionId === 's-1')
  assert.equal(ours.changed, true)
  assert.equal(ours.updatedAt, process.env.FAKE_S1_UPDATED)

  // Opening it: a reset, then the agent's history in full, replacing what was kept here.
  const first = await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  const before = first.events[first.events.length - 1].seq
  const reset = await phone.sessionEvent(session.id, (e) => e.kind === 'reset')
  assert.ok(reset.seq > before)
  const user = await phone.sessionEvent(session.id, (e) => e.kind === 'user' && e.seq > reset.seq)
  assert.equal(user.text, 'earlier question')
  await phone.sessionEvent(session.id, (e) => e.kind === 'notice' && e.code === 'resumed')
  const again = await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  assert.equal(again.events[0].kind, 'reset')
  assert.equal(again.truncated, true)
  assert.equal(fs.readFileSync(path.join(dir, 'sessions', session.id + '.jsonl'), 'utf8').split('\n')[0].includes('"reset"'), true)

  // In sync now: the next turn goes on from there, and opening it again within the check interval
  // reloads nothing.
  delete process.env.FAKE_S1_UPDATED
  await phone.call('sessions.prompt', { id: session.id, text: 'hello' })
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  await new Promise((resolve) => setTimeout(resolve, 300))
  const { events } = await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  assert.equal(events.filter((e) => e.kind === 'reset').length, 1)
})

test('a session kept in sync is never reloaded when opened', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', { id: session.id, text: 'hello' })
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  // The agent lists it as last changed when this daemon last had it (its default, 2026-01-01, is older).
  await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  await new Promise((resolve) => setTimeout(resolve, 500))
  const { events } = await phone.call('sessions.watch', { id: session.id, afterSeq: 0 })
  assert.equal(events.filter((e) => e.kind === 'reset').length, 0)
  assert.equal((await phone.call('sessions.history', { agent: 'fake', cwd: dir })).sessions[0].changed, false)
})

test('prompts with file attachments save them in the session folder and pass their paths', async (t) => {
  const { phone, dir } = await setup(t)
  assert.ok(phone.hello.caps.includes('agents.files.v1'))
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.prompt', {
    id: session.id,
    text: 'check this',
    files: [{ name: '../notes.txt', mimeType: 'text/plain', data: Buffer.from('hello file').toString('base64') }]
  })
  const user = await phone.sessionEvent(session.id, (e) => e.kind === 'user')
  assert.deepEqual(user.files, ['notes.txt'])
  await phone.sessionEvent(session.id, (e) => e.kind === 'turn_end')
  const uploads = fs.readdirSync(path.join(dir, '.dsh-go-uploads'))
  assert.equal(uploads.length, 1)
  assert.ok(uploads[0].endsWith('-notes.txt'))
  assert.equal(fs.readFileSync(path.join(dir, '.dsh-go-uploads', uploads[0]), 'utf8'), 'hello file')
})

test('sessions.watch enforces a byte budget so large histories stay bounded', async (t) => {
  const { d, phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  const s = d.sessions.get(session.id)
  for (let i = 0; i < 20; i++) {
    s.append({ kind: 'update', update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'x'.repeat(200) } } })
  }
  const small = s.since(0, 1500, 1000)
  assert.equal(small.truncated, true)
  assert.ok(small.events.length > 0 && small.events.length < 20)
  assert.equal(small.events[small.events.length - 1].seq, s.seq)
})

test('sessions.rename updates and broadcasts the session title', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  const renamed = await phone.call('sessions.rename', { id: session.id, title: '  My   Title  ' })
  assert.equal(renamed.session.title, 'My Title')
  const { sessions } = await phone.call('sessions.list')
  assert.equal(sessions[0].title, 'My Title')
})

test('sessions.setModel and sessions.setConfig update ACP configOptions and broadcast', async (t) => {
  const { phone, dir } = await setup(t)
  assert.ok(phone.hello.caps.includes('agents.config.v1'))
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  const idle = await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  assert.equal(idle.data.configOptions[0].currentValue, 'sonnet')

  const modelRes = await phone.call('sessions.setModel', { id: session.id, modelId: 'opus' })
  assert.equal(modelRes.session.configOptions[0].currentValue, 'opus')

  const cfgRes = await phone.call('sessions.setConfig', { id: session.id, configId: 'thought_level', value: 'high' })
  assert.equal(cfgRes.session.configOptions[1].currentValue, 'high')
})

test('sessions.refreshConfig loads missing configOptions and preserves chosen model/effort across restart', async (t) => {
  const { d, phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  await phone.call('sessions.setModel', { id: session.id, modelId: 'opus' })
  await phone.call('sessions.setConfig', { id: session.id, configId: 'thought_level', value: 'high' })

  // Stop process to simulate daemon restart; fake agent resets to sonnet/medium on session/load.
  const s = d.sessions.get(session.id)
  await s.stopProcess()
  const refreshed = await phone.call('sessions.refreshConfig', { id: session.id })
  assert.equal(refreshed.session.status, 'idle')
  assert.equal(refreshed.session.configOptions[0].currentValue, 'opus')
  assert.equal(refreshed.session.configOptions[1].currentValue, 'high')

  // Simulate a legacy session persisted without configOptions/models and an adapter that emits config_option_update during replay.
  await s.stopProcess()
  delete s.meta.configOptions
  delete s.meta.models
  const loaded = await phone.call('sessions.refreshConfig', { id: session.id, env: { FAKE_LOAD_CONFIG_NOTIFY: '1' } })
  assert.ok(Array.isArray(loaded.session.configOptions) && loaded.session.configOptions.length === 2)
  assert.equal(loaded.session.configOptions[0].currentValue, 'sonnet')
})

test('antigravity exposes and updates toolPermission in settings.json without clobbering other keys', async (t) => {
  const settingsDir = tmpDir()
  const settingsFile = path.join(settingsDir, 'settings.json')
  fs.writeFileSync(settingsFile, JSON.stringify({ model: 'Gemini 4 Neon (High)', toolPermission: 'request-review', custom: 1 }, null, 2))
  const { dir, phone } = await setup(t, { env: { DSH_GO_LINK_AGY_SETTINGS: settingsFile } })
  // Override antigravity in agents.json to run our fake ACP agent so the test does not need real agy.
  const agentsPath = path.join(dir, 'agents.json')
  const agents = JSON.parse(fs.readFileSync(agentsPath, 'utf8'))
  agents.antigravity = { name: 'Antigravity', needs: '', command: [process.execPath, FAKE], bypass: { args: ['--skip'] } }
  fs.writeFileSync(agentsPath, JSON.stringify(agents))
  // Wait out/clear agentCache by creating directly via daemon with fresh registry? Setup runs with a 3s cache; let's expire it via a tiny call after or override before setup.
  // Actually let's check: setup already read agents.json on demand, and we haven't called agents.list yet!
  const { session } = await phone.call('sessions.new', { agent: 'antigravity', cwd: dir })
  const idle = await phone.event((f) => f.name === 'sessions' && f.data.id === session.id && f.data.status === 'idle')
  const tp = idle.data.configOptions.find((o) => o.id === 'tool_permission')
  assert.ok(tp)
  assert.equal(tp.category, 'tool_permission')
  assert.equal(tp.currentValue, 'request-review')

  const updated = await phone.call('sessions.setConfig', { id: session.id, configId: 'tool_permission', value: 'proceed-in-sandbox' })
  assert.equal(updated.session.status, 'stopped')
  assert.equal(updated.session.configOptions.find((o) => o.id === 'tool_permission').currentValue, 'proceed-in-sandbox')

  const saved = JSON.parse(fs.readFileSync(settingsFile, 'utf8'))
  assert.equal(saved.toolPermission, 'proceed-in-sandbox')
  assert.equal(saved.model, 'Gemini 4 Neon (High)')
  assert.equal(saved.custom, 1)

  await assert.rejects(() => phone.call('sessions.setConfig', { id: session.id, configId: 'tool_permission', value: 'bogus' }), { code: 'bad_config' })
})

test('agent delivers files and images via send_file, markdown auto-detect, and chunked sessions.readFile', async (t) => {
  const { d, phone, dir } = await setup(t)
  const imgPath = path.join(dir, 'chart.png')
  const imgPayload = Buffer.alloc(6000, 0x42)
  fs.writeFileSync(imgPath, imgPayload)
  const docPath = path.join(dir, 'report.txt')
  fs.writeFileSync(docPath, 'hello from remote computer')

  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })
  await waitFor(() => [...d.channels.values()].some((c) => c.session && c.session.id === session.id && c.initialized))
  const ch = [...d.channels.values()].find((c) => c.session && c.session.id === session.id)

  // Bound MCP channel exposes `send_file` in tools/list and handles it host-side.
  const sentLines = []
  const origWrite = ch.sock.write.bind(ch.sock)
  ch.sock.write = (chunk, ...rest) => {
    sentLines.push(String(chunk))
    return origWrite(chunk, ...rest)
  }
  d.fromAgent(ch, JSON.stringify({ jsonrpc: '2.0', id: 901, method: 'tools/list', params: {} }))
  const toolsReply = JSON.parse(sentLines.pop().trim())
  assert.ok(toolsReply.result.tools.some((tool) => tool.name === 'send_file'))

  d.fromAgent(ch, JSON.stringify({
    jsonrpc: '2.0',
    id: 902,
    method: 'tools/call',
    params: { name: 'send_file', arguments: { path: 'chart.png', caption: 'Latest chart' } }
  }))
  const callReply = JSON.parse(sentLines.pop().trim())
  assert.equal(callReply.result.isError, undefined)
  const meta = JSON.parse(callReply.result.content[0].text)
  assert.equal(meta.ok, true)
  assert.equal(meta.name, 'chart.png')
  assert.equal(meta.mimeType, 'image/png')
  assert.equal(meta.isImage, true)

  const fileEv = await phone.sessionEvent(session.id, (e) => e.kind === 'file' && e.fileId === meta.fileId)
  assert.equal(fileEv.caption, 'Latest chart')

  // Chunked readFile reconstructs exact bytes.
  const chunks = []
  let offset = 0
  while (true) {
    const r = await phone.call('sessions.readFile', { id: session.id, fileId: meta.fileId, offset, maxBytes: 2048 })
    const buf = Buffer.from(r.data, 'base64')
    chunks.push(buf)
    offset += buf.length
    if (r.done) break
  }
  assert.deepEqual(Buffer.concat(chunks), imgPayload)

  // Markdown file link in assistant answer is auto-delivered on turn end.
  await phone.call('sessions.prompt', { id: session.id, text: `See [report](file://${docPath})` })
  const autoEv = await phone.sessionEvent(session.id, (e) => e.kind === 'file' && e.name === 'report.txt')
  assert.equal(autoEv.isImage, false)
  const docChunk = await phone.call('sessions.readFile', { id: session.id, fileId: autoEv.fileId })
  assert.equal(Buffer.from(docChunk.data, 'base64').toString('utf8'), 'hello from remote computer')
  assert.equal(docChunk.done, true)
})

test('chunked uploads assemble files and images across chunks, support cancel, and attach to sessions.prompt', async (t) => {
  const { phone, dir } = await setup(t)
  const { session } = await phone.call('sessions.new', { agent: 'fake', cwd: dir })

  // Multi-chunk regular file with a very long CJK filename (> 255 UTF-8 bytes raw).
  const longName = `${'超长中文上传文档'.repeat(18)}.txt`
  const payload = Buffer.from('chunk-1-content|' + 'x'.repeat(4096) + '|chunk-2-end')
  const part1 = payload.subarray(0, 2048)
  const part2 = payload.subarray(2048)
  const c1 = await phone.call('sessions.uploadChunk', {
    id: session.id,
    name: longName,
    mimeType: 'text/plain',
    offset: 0,
    data: part1.toString('base64'),
    done: false
  })
  assert.equal(c1.done, false)
  assert.equal(c1.offset, part1.length)
  const c2 = await phone.call('sessions.uploadChunk', {
    id: session.id,
    uploadId: c1.uploadId,
    offset: c1.offset,
    data: part2.toString('base64'),
    done: true
  })
  assert.equal(c2.done, true)
  assert.equal(c2.size, payload.length)

  // Chunked image upload (asImage: true).
  const imgBytes = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
  const i1 = await phone.call('sessions.uploadChunk', {
    id: session.id,
    name: 'pic.png',
    mimeType: 'image/png',
    asImage: true,
    offset: 0,
    data: imgBytes.toString('base64'),
    done: true
  })
  assert.equal(i1.done, true)

  // Cancelled upload is cleaned up and rejected if passed to prompt.
  const cancelled = await phone.call('sessions.uploadChunk', {
    id: session.id,
    name: 'drop.bin',
    offset: 0,
    data: Buffer.from('temp').toString('base64'),
    done: true
  })
  await phone.call('sessions.cancelUpload', { id: session.id, uploadId: cancelled.uploadId })
  await assert.rejects(
    () => phone.call('sessions.prompt', { id: session.id, text: 'bad', uploadedFiles: [cancelled.uploadId] }),
    { code: 'not_found' }
  )

  // Prompt consumes both uploaded image and file; saved file matches exact bytes.
  await phone.call('sessions.prompt', {
    id: session.id,
    text: 'check chunked uploads',
    uploadedFiles: [i1.uploadId, c2.uploadId]
  })
  const userEv = await phone.sessionEvent(session.id, (e) => e.kind === 'user' && e.text === 'check chunked uploads')
  assert.equal(userEv.images, 1)
  assert.deepEqual(userEv.files, [longName])
  const uploadDir = path.join(dir, '.dsh-go-uploads')
  const savedNames = fs.readdirSync(uploadDir).filter((f) => !f.startsWith('.staging-'))
  assert.equal(savedNames.length, 1)
  assert.ok(Buffer.byteLength(savedNames[0], 'utf8') < 255)
  assert.deepEqual(fs.readFileSync(path.join(uploadDir, savedNames[0])), payload)
})
