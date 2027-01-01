import { strict as assert } from 'node:assert'
import { spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { test, type TestContext } from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { readReport } from '../measure-patchbay-head-stalls.mts'

const program = fileURLToPath(new URL('../measure-patchbay-head-stalls.mts', import.meta.url))
const start = Date.parse('2026-12-15') / 1000
const keeper = { kind: 'keeper', name: 'reader', wake: 'carry' }
const other = { ...keeper, name: 'other' }
const refused = { kind: 'refused', detail: 'busy' }
const delivered = { kind: 'delivered', row_id: null }
function line(at: number, event_id: string, receiver: object, outcome: object = delivered,
              patch_id = 'alpha', source = 'goal:fixture', cable_id = 'inbox') {
  return JSON.stringify({ at: start + at, patch_id, cable_id, event: { source, event_id }, receiver, outcome })
}
function arrival(event_id: string, offset: number) {
  return JSON.stringify({ event_id, ts: new Date((start + offset) * 1000).toISOString() })
}

function workspace(t: TestContext, passages: string[], ledger: string[] = []) {
  const base = mkdtempSync(join(tmpdir(), 'patchbay-stalls-'))
  t.after(() => rmSync(base, { recursive: true, force: true }))
  const root = join(base, '.masc'), month = join(root, 'patchbay-passages', '2026-12')
  mkdirSync(month, { recursive: true })
  writeFileSync(join(month, '15.jsonl'), passages.join('\n'))
  if (ledger.length) writeFileSync(join(root, 'goal_events.jsonl'), ledger.join('\n'))
  return {
    base, webhook: join(root, 'lane-webhook-inbound.sqlite3'), month,
    async read(...args: string[]) {
      const r = await readReport(['--base', base, ...args])
      assert.equal(r.kind, 'report')
      return r
    },
    exit(...args: string[]) {
      const r = spawnSync(process.execPath, [program, '--base', base, ...args], { encoding: 'utf8' })
      assert.ifError(r.error)
      assert.equal(r.signal, null)
      return r.status
    },
  }
}

for (const kind of ['addon_refresh', 'addon_act']) {
  test(`${kind} identifies runs and cables independently across patches`, async t => {
    const addon = { kind, installation_id: 'cart', run_id: 'first', ...(kind === 'addon_act' && { action_id: 'save' }) }
    const w = workspace(t, [
      line(1, 'head', keeper, refused), line(1, 'head', addon, refused, 'addon'),
      line(120, 'head', keeper, refused, 'beta'), line(240, 'head', keeper),
      line(241, 'same', addon), line(242, 'other', { ...addon, run_id: 'second' }),
    ], [arrival('head', 0), arrival('same', 60), arrival('other', 61)])
    const report = await w.read()
    assert.equal(report.partial, false)
    assert.equal(report.lateBehind, 1)
    const [head] = report.heads
    assert(Array.isArray(head.behind))
    assert.deepEqual(head.behind.map(l => [l.event.id, l.seconds]), [['other', 181]])
    assert.deepEqual(head.refusals.map(r => r.cable).sort(), ['addon/inbox', 'alpha/inbox', 'beta/inbox'])
    assert(!existsSync(w.webhook))
  })
}

test('one tail can wait behind two refusals and a late first pass can itself become a head', async t => {
  const w = workspace(t, [
    line(240, 'first', keeper, refused), line(480, 'first', keeper),
    line(481, 'second', keeper, refused), line(720, 'second', other), line(721, 'tail', other),
  ], [arrival('first', 0), arrival('second', 10), arrival('tail', 20)])
  const report = await w.read()
  assert.deepEqual(report.heads.map(h => h.event.id), ['first', 'second'])
  assert.equal(report.lateBehind, 2)
  assert.deepEqual(report.lateWithoutHead.map(r => [r.event.id, r.seconds]), [['first', 240]])
})

test('Unicode line and paragraph separators in free text preserve the JSONL row and its ledger place', async t => {
  const detail = 'one\u2028two\u2029three'
  const head = JSON.stringify({ ...JSON.parse(arrival('head', 0)), reason: detail })
  const w = workspace(t, [
    line(1, 'head', keeper, { kind: 'refused', detail }),
    line(240, 'head', keeper), line(241, 'tail', other),
  ], [head, arrival('tail', 10)])
  const r = await w.read()
  assert.equal(r.partial, false)
  assert.equal(r.goal.notJson, 0)
  assert.equal(r.lateBehind, 1)
  assert.equal(r.lateWithoutHead.length, 0)
})

test('the window is half open, including fractions and explicit zone offsets', async t => {
  const w = workspace(t, [line(5, 'head', keeper)])
  writeFileSync(join(w.month, '16.jsonl'), '{"at":')
  for (const [until, status] of [
    ['2026-12-16', 0], ['2026-12-16T09:00:00+09:00', 0], ['2026-12-16T00:00:01Z', 1],
    ['2026-12-15', 2], ['2026-12-15T00:00:05Z', 2], ['2026-12-15T00:00:05.00001Z', 0],
    ['2026-12-15T00:00:06Z', 0], ['2026-12-15T00:00:06', 2], ['2026-02-29', 2],
  ] as const) assert.equal(w.exit('--until', until), status, until)
  assert.equal(w.exit('--since', '2026-12-15T00:00:05Z', '--until', '2026-12-16'), 0)
  assert.equal(w.exit('--since', '2026-12-15T00:00:05.00001Z', '--until', '2026-12-16'), 2)
  await assert.rejects(readReport([]))
  await assert.rejects(readReport(['--base', '~/unknown']))
})

test('only structured outcomes count, and the same ID in the Task outbox never joins a Goal', async t => {
  const w = workspace(t, [
    line(10, 'event', keeper, refused, 'alpha', 'domain:tasks'),
    line(191, 'event', keeper, refused, 'alpha', 'domain:verifier'),
    line(15, 'event', keeper), line(196, 'event', keeper),
    line(15, 'other', keeper, { kind: 'not_delivered', reason: 'gate_shut' }),
    line(195, 'other', keeper, refused),
    line(220, 'board', keeper, delivered, 'alpha', 'board:goal:fixture'),
  ], [arrival('event', 0), arrival('other', 1)])
  const report = await w.read()
  assert.deepEqual(report.heads.map(h => [h.event.store, h.behind]), [['tasks', 'tasks']])
  assert.deepEqual(report.repeated.map(e => e.store), ['goals'])
  assert.equal(report.outside, 1)
  const lowered = await w.read('--stall-seconds', '179')
  assert.deepEqual(lowered.heads.map(h => h.event.id), ['event', 'other'])
  assert.equal(lowered.heads[1].refusals[0].rounds.size, 1)
})

for (const receiver of [{ kind: 'walk', walk_id: 'review' }, { kind: 'panel', preset: 'review' }]) {
  test(`a ${receiver.kind} belongs to its patch, irrespective of which cable supplied it`, async t => {
    const w = workspace(t, [
      line(1, 'head', receiver, refused), line(250, 'head', receiver),
      line(251, 'local', receiver, delivered, 'alpha', 'goal:fixture', 'alternate'),
      line(252, 'remote', receiver, delivered, 'beta'),
    ], [arrival('head', 0), arrival('local', 5), arrival('remote', 6)])
    const report = await w.read()
    assert.equal(report.partial, false)
    const { behind } = report.heads[0]
    assert(Array.isArray(behind))
    assert.deepEqual(behind.map(item => item.event.id), ['remote'])
  })
}

test('a missing delivery row or an unknown reason never proves receipt', async t => {
  const w = workspace(t, [
    line(5, 'head', keeper, refused), line(250, 'head', keeper),
    line(251, 'missing', other, { kind: 'already_held' }),
    line(252, 'blank', other, { kind: 'delivered', row_id: '  ' }),
    line(253, 'invalid', other, { kind: 'not_delivered', reason: 'refused' }),
    line(254, 'held', other, { kind: 'already_held', row_id: 'row-1' }),
  ], ['head', 'missing', 'blank', 'invalid', 'held'].map(arrival))
  const report = await w.read()
  assert.equal(report.partial, true)
  assert.equal(report.unread.length, 3)
  const { behind } = report.heads[0]
  assert(Array.isArray(behind))
  assert.deepEqual(behind.map(item => item.event.id), ['held'])
  assert.equal(w.exit(), 1)
})

test('webhook row order, held receivers and pending sequence come from the same read-only store', async t => {
  const ids = ['a', 'b', 'c', 'd', 'e', 'f'].map(c => 'webhook:' + c.repeat(64))
  const [head, before, walk, reply, jack, edge] = ids
  const w = workspace(t, [
    line(5, head, { kind: 'connector_turn', keeper: 'reader' }, refused),
    line(250, head, keeper), line(255, before, other),
    line(256, walk, { kind: 'walk', walk_id: 'review' }, { kind: 'already_held', row_id: 'saved' }),
    line(257, reply, { kind: 'connector_reply', keeper: 'reader' }),
    line(258, jack, { kind: 'cable_end', jack: 'keeper:reader.in.inbox' }),
    line(259, edge, { kind: 'tool_run', keeper: 'reader' }),
  ])
  const db = new DatabaseSync(w.webhook)
  try {
    db.exec('CREATE TABLE observations(sequence INTEGER PRIMARY KEY, event TEXT, at REAL, accepted INTEGER)')
    const insert = db.prepare('INSERT INTO observations VALUES (?, ?, ?, ?)')
    for (const [i, id] of [before, head, walk, reply, jack, edge].entries())
      insert.run(i + 1, id, start + (id === edge ? 250 : i), i < 2 ? 1 : 0)
  } finally { db.close() }
  const previous = readFileSync(w.webhook)
  const report = await w.read()
  assert.equal(report.partial, false)
  assert.deepEqual(report.webhook.oldest, { place: 3, at: start + 2 })
  const [result] = report.heads
  assert.equal(result.event.store, 'webhook')
  assert(Array.isArray(result.behind))
  assert.deepEqual(result.behind.map(r => [r.event.id, r.seconds]), [[walk, 254], [reply, 254]])
  assert.deepEqual(report.lateWithoutHead.map(r => r.event.id), [before])
  assert.deepEqual(readFileSync(w.webhook), previous)
})

test('a short exclusive webhook commit leaves the read-only CLI a complete report', async t => {
  const id = 'webhook:' + 'a'.repeat(64)
  const w = workspace(t, [line(1, id, keeper, refused), line(242, id, keeper)])
  const writer = new DatabaseSync(w.webhook)
  try {
    writer.exec('PRAGMA journal_mode=DELETE; CREATE TABLE observations(sequence INTEGER PRIMARY KEY, event TEXT, at REAL, accepted INTEGER)')
    writer.exec('BEGIN EXCLUSIVE')
    writer.prepare('INSERT INTO observations VALUES (1, ?, ?, 0)').run(id, start)
    // Use another process so its synchronous SQLite read cannot block the
    // writer. Reproduce the reported 1.5 s lock, without a timing assertion.
    const reader = spawn(process.execPath, [program, '--base', w.base], { stdio: 'ignore' })
    const done = once(reader, 'close')
    await once(reader, 'spawn')
    const [[code, signal]] = await Promise.all([done, delay(1500).then(() => writer.exec('COMMIT'))])
    assert.equal(signal, null)
    assert.equal(code, 0)
  } finally { writer.close() }
})

test('unknown wire data and corrupt SQLite keep readable evidence and return partial', async t => {
  const w = workspace(t, [
    line(3, 'bad', { kind: 'unknown' }), line(4, 'bad', keeper, { kind: 'mystery' }),
    line(5, 'head', { kind: 'panel', preset: 'fixture' }, refused), line(186, 'head', keeper),
  ], ['not-json', '{}', '{"event_id":"older","ts":"2026-12-15"}', arrival('head', 0)])
  const first = await w.read()
  assert.equal(first.partial, true)
  assert.equal(first.unread.length, 2)
  assert.deepEqual([first.goal.notJson, first.goal.noIdentity], [1, 2])
  assert.equal(first.heads[0].event.id, 'head')
  writeFileSync(join(w.month, '15.jsonl'), line(1, 'valid', keeper))
  writeFileSync(w.webhook, 'broken')
  const second = await w.read()
  assert(second.webhook.failure)
  assert.equal(second.read, 1)
  assert.equal(w.exit(), 1)
})
