#!/usr/bin/env node
// Read-only measurement from RFC "One Keeper's lasting refusal", section 7.
// The threshold describes retained records. It never changes delivery or retries.
import { createReadStream } from 'node:fs'
import { readdir, stat } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { parseArgs } from 'node:util'
import { notDeliveredReasons } from '../dashboard/src/lib/patchbay-passage-reasons.ts'

const usage = `node scripts/measure-patchbay-head-stalls.mts --base DIRECTORY
  [--since DAY|ZONED_TIME] [--until DAY|ZONED_TIME] [--stall-seconds SECONDS]
Read .masc under DIRECTORY. Use a UTC day (2026-12-16) or a zoned instant
(2026-12-16T09:30:00+09:00). The start is inclusive and the end exclusive.
The default threshold is 180 seconds. Exit 1 for a partial report, 2 for
invalid arguments or no records in the selected window.`

type Store = 'webhook' | 'goals' | 'tasks'
type Arrival = { place: number; at: number }
type Rows = Map<string, Arrival>
type Receiver = { key: string; label: string; jack: boolean }
type Refusal = { receiver: Receiver; cable: string; detail: string; rounds: Set<number> }
type Event = {
  store: Store; id: string; first: number; last: number; rounds: Set<number>
  held: Map<string, string>; refusals: Map<string, Refusal>
}
type Late = { event: Event; receivers: string[]; seconds: number }
type Head = {
  event: Event; refusals: Refusal[]
  behind: Late[] | 'tasks' | 'unread' | 'unplaced'
}
type Source = Record<string, unknown>

function object(value: unknown): value is Source {
  return !!value && typeof value === 'object' && !Array.isArray(value)
}

function text(value: unknown): string {
  if (typeof value !== 'string' || !value.trim()) throw new Error('missing non-blank text field')
  return value
}

// The stored identities from Patchbay_passage.receiver_to_yojson. The tuple
// is the key. Spaces in the label must never join two different Add-on runs.
function receiver(row: Source, patch: string | undefined): Receiver {
  const kind = text(row.kind)
  let ids: string[]
  switch (kind) {
    case 'keeper':
      if (!['steer', 'now', 'at_tick', 'carry'].includes(text(row.wake))) throw new Error('unknown wake mode')
      ids = [text(row.name)]
      break
    case 'addon_refresh': ids = [text(row.run_id), text(row.installation_id)]; break
    case 'addon_act': ids = [text(row.run_id), text(row.installation_id), text(row.action_id)]; break
    // A panel or walk belongs to a patch. Multiple cables may target it.
    case 'panel': ids = [text(patch), text(row.preset)]; break
    case 'walk': ids = [text(patch), text(row.walk_id)]; break
    case 'connector_turn':
    case 'connector_reply':
    case 'tool_run': ids = [text(row.keeper)]; break
    case 'cable_end': ids = [text(row.jack)]; break
    default: throw new Error('unknown receiver')
  }
  return { key: JSON.stringify([kind, ...ids]), label: [kind, ...ids].join(' '), jack: kind === 'cable_end' }
}

const reasons = new Set<string>(notDeliveredReasons)
function outcome(row: Source) {
  switch (row.kind) {
    case 'delivered':
    case 'already_held':
      if (row.kind === 'already_held' || row.row_id !== null) text(row.row_id)
      return { kind: 'held' } as const
    case 'refused':
      if (typeof row.detail !== 'string') throw new Error('missing refusal detail')
      return { kind: 'refused', detail: row.detail } as const
    case 'not_delivered':
      if (!reasons.has(text(row.reason))) throw new Error('unknown non-delivery reason')
      return { kind: 'not_delivered' } as const
    default: throw new Error('unknown outcome')
  }
}

// The webhook's event ID identifies its ledger, independently of its source
// module. Task and Goal producers use Patchbay_first_class module addresses.
function storeOf(id: string, source: string): Store | undefined {
  if (/^webhook:[0-9a-f]{64}$/.test(id)) return 'webhook'
  if (source === 'domain:tasks' || source === 'domain:verifier') return 'tasks'
  const [kind, ...components] = source.split(':')
  if (kind !== 'goal') return undefined
  const goal = components.join(':')
  if (!goal || goal.trim() !== goal) throw new Error('invalid goal address')
  return 'goals'
}

function passage(raw: string) {
  const row: unknown = JSON.parse(raw)
  if (!object(row) || !object(row.event) || !object(row.receiver) || !object(row.outcome)
      || typeof row.at !== 'number' || !Number.isFinite(row.at)) throw new Error('invalid passage')
  const id = text(row.event.event_id)
  const store = storeOf(id, text(row.event.source))
  const patch = row.patch_id === undefined ? undefined : text(row.patch_id)
  return { at: row.at, store, id, patch, cable: text(row.cable_id),
    target: receiver(row.receiver, patch), result: outcome(row.outcome) }
}

function addLine(events: Map<string, Event>, store: Store, line: ReturnType<typeof passage>) {
  const { id, at, target, result, patch, cable } = line
  let event = events.get(id)
  if (!event) {
    event = { store, id, first: at, last: at, rounds: new Set(), held: new Map(), refusals: new Map() }
    events.set(id, event)
  }
  event.first = Math.min(at, event.first)
  event.last = Math.max(at, event.last)
  event.rounds.add(at)
  if (result.kind === 'held' && !target.jack) event.held.set(target.key, target.label)
  if (result.kind !== 'refused') return
  const key = JSON.stringify([target.key, patch, cable, result.detail])
  let refusal = event.refusals.get(key)
  if (!refusal) {
    refusal = { receiver: target, cable: patch === undefined ? cable : `${patch}/${cable}`,
      detail: result.detail, rounds: new Set() }
    event.refusals.set(key, refusal)
  }
  refusal.rounds.add(at)
}

type ByStore = Record<Store, Map<string, Event>>
function measure(stores: ByStore, arrivals: Partial<Record<Store, Rows>>, seconds: number, start: number) {
  const heads: Head[] = [], repeated: Event[] = []
  const behindAny = new Set<Event>(), covered = new Set<Event>()
  const unlinked = new Map<Store, number>()
  const late: { event: Event; arrival: Arrival; seconds: number }[] = []
  let unplaced = 0
  const events = Object.values(stores).flatMap(group => [...group.values()])
  for (const event of events.sort((a, b) => a.first - b.first)) {
    if (event.last - event.first <= seconds) continue
    const refusals = [...event.refusals.values()]
    if (!refusals.length) {
      repeated.push(event)
      continue
    }
    if (event.store === 'tasks') {
      heads.push({ event, refusals, behind: 'tasks' })
      continue
    }
    const rows = arrivals[event.store]
    const head = rows?.get(event.id)
    if (!rows || !head) {
      if (rows) unplaced++
      heads.push({ event, refusals, behind: rows ? 'unplaced' : 'unread' })
      continue
    }
    const refusing = new Set(refusals.map(r => r.receiver.key))
    const behind: Late[] = []
    for (const [id, arrival] of rows) {
      if (arrival.place <= head.place || arrival.at >= event.last) continue
      const next = stores[event.store].get(id)
      if (!next) continue
      // A row may wait for more than one head, then itself become a head.
      covered.add(next)
      const receivers = [...next.held].filter(([key]) => !refusing.has(key)).map(([, name]) => name)
      if (receivers.length) {
        behind.push({ event: next, receivers: receivers.sort(), seconds: next.first - arrival.at })
        behindAny.add(next)
      }
    }
    heads.push({ event, refusals, behind })
  }
  for (const event of events) {
    const rows = arrivals[event.store]
    if (!rows) continue
    const arrival = rows.get(event.id)
    if (!arrival) {
      unlinked.set(event.store, (unlinked.get(event.store) ?? 0) + 1)
      continue
    }
    const delay = event.first - arrival.at
    if (arrival.at >= start && event.held.size && !covered.has(event) && delay > seconds)
      late.push({ event, arrival, seconds: delay })
  }
  late.sort((a, b) => a.arrival.at - b.arrival.at)
  return { heads, repeated, lateBehind: behindAny.size, lateWithoutHead: late, unplaced, unlinked }
}

// Do not let Date guess the host time zone or normalize an invalid calendar
// day. Keep fractions finer than a millisecond for half-open passage windows.
function instant(value: string, allowDay: boolean): number {
  const match = /^(\d{4}-\d\d-\d\d)(?:[T ]([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d)(\.\d+)?)?(Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d))?$/.exec(value)
  if (!match || (!allowDay && !match[2])) throw new Error('expected a UTC day or a zoned instant')
  const [, day, hour, minute, second, fraction, zone] = match
  const midnight = Date.parse(day)
  if (!Number.isFinite(midnight) || new Date(midnight).toISOString().slice(0, 10) !== day)
    throw new Error('invalid calendar day')
  if (!hour) return midnight / 1000
  return Date.parse(`${day}T${hour}:${minute}:${second ?? '00'}${zone}`) / 1000 + Number(fraction ?? 0)
}

function iso(at: number) {
  return new Date(Math.floor(at) * 1000).toISOString().replace('.000Z', 'Z')
}

function missing(error: unknown) {
  return object(error) && error.code === 'ENOENT'
}

async function lines(file: string, visit: (raw: string, number: number) => void) {
  // Yojson records end at LF. U+2028 and U+2029 inside strings are data,
  // even on Node versions where readline treats them as line endings.
  let number = 0, pending = ''
  function consume(raw: string) {
    number++
    if (raw.trim()) visit(raw, number)
  }
  for await (const chunk of createReadStream(file, { encoding: 'utf8' })) {
    const records = (pending + chunk).split('\n')
    pending = records.pop()!
    for (const raw of records) consume(raw)
  }
  if (pending) consume(pending)
}

async function goals(file: string) {
  const rows: Rows = new Map()
  let notJson = 0, noIdentity = 0
  let failure: string | undefined
  try {
    await lines(file, (raw, place) => {
      let row: unknown
      try { row = JSON.parse(raw) } catch { notJson++; return }
      if (!object(row)) { notJson++; return }
      try {
        rows.set(text(row.event_id), { place, at: instant(text(row.ts), false) })
      } catch { noIdentity++ }
    })
  } catch (error) {
    if (!missing(error)) failure = String(error)
  }
  return { rows, notJson, noIdentity, failure }
}

async function webhooks(file: string) {
  const rows: Rows = new Map()
  let oldest: Arrival | undefined
  try {
    // An absent store is empty. Never open it for creation or repair.
    await stat(file)
    const { DatabaseSync } = await import('node:sqlite')
    // Match Sqlite_file.busy_timeout_ms when a live Delete-journal writer commits.
    const db = new DatabaseSync(file, { readOnly: true, timeout: 5000 })
    try {
      const query = db.prepare('SELECT sequence, event, at, accepted FROM observations ORDER BY sequence')
      for (const { sequence, event, at, accepted } of query.iterate()) {
        if (typeof sequence !== 'number' || !Number.isSafeInteger(sequence)
            || typeof at !== 'number' || !Number.isFinite(at) || (accepted !== 0 && accepted !== 1))
          throw new Error('invalid webhook row')
        const arrival = { place: sequence, at }
        rows.set(text(event), arrival)
        if (accepted === 0 && !oldest) oldest = arrival
      }
    } finally {
      db.close()
    }
  } catch (error) {
    if (!missing(error)) return { failure: String(error) }
  }
  return { rows, oldest }
}

async function daysIn(root: string, since: number | undefined, until: number, unread: string[]) {
  const days: { date: string; at: number; file: string }[] = []
  const first = since === undefined ? undefined : iso(since).slice(0, 10)
  let months: string[]
  try { months = await readdir(root) } catch (error) {
    if (!missing(error)) unread.push(String(error))
    return days
  }
  for (const month of months.sort()) {
    if (!/^\d{4}-\d\d$/.test(month)) continue
    let files: string[]
    try { files = await readdir(join(root, month)) } catch (error) {
      unread.push(String(error))
      continue
    }
    for (const name of files.sort()) {
      const day = /^(\d\d)\.jsonl$/.exec(name)
      if (!day) continue
      const date = `${month}-${day[1]}`, file = join(root, month, name)
      try {
        const at = instant(date, true)
        if ((!first || date >= first) && at < until) days.push({ date, at, file })
      } catch { unread.push(`${file}: not a calendar day`) }
    }
  }
  return days
}

// Keep the result structured until the CLI renders it. Partial data always
// has an explicit disposition, even when every selected line was unreadable.
export async function readReport(args: string[]) {
  const { values } = parseArgs({ args, options: {
    base: { type: 'string' }, since: { type: 'string' }, until: { type: 'string' },
    'stall-seconds': { type: 'string', default: '180' }, help: { type: 'boolean', short: 'h' },
  } })
  if (values.help) return { kind: 'help' } as const
  const base = values.base?.trim()
  if (!base || base[0] === '~') throw new Error('--base requires an explicit, expanded directory')
  const seconds = Number(values['stall-seconds'])
  if (!values['stall-seconds']?.trim() || !Number.isFinite(seconds) || seconds < 0)
    throw new Error('expected non-negative finite --stall-seconds')
  const since = values.since === undefined ? undefined : instant(values.since, true)
  const until = values.until === undefined ? Infinity : instant(values.until, true)
  const window = `${since === undefined ? 'the first day kept' : iso(since)} .. ${until === Infinity ? 'the last line' : iso(until)}`
  const masc = resolve(base, '.masc'), root = join(masc, 'patchbay-passages')
  const stores: ByStore = { goals: new Map(), webhook: new Map(), tasks: new Map() }
  const unread: string[] = []
  const days = await daysIn(root, since, until, unread)
  const start = since ?? days[0]?.at ?? -Infinity
  let read = 0, outside = 0
  for (const { file } of days) {
    try {
      await lines(file, (raw, number) => {
        let line
        try { line = passage(raw) } catch (error) {
          unread.push(`${file}:${number}: ${error instanceof SyntaxError ? 'not JSON' : String(error)}`)
          return
        }
        if (line.at < start || line.at >= until) return
        read++
        if (line.store === undefined) outside++
        else addLine(stores[line.store], line.store, line)
      })
    } catch (error) { unread.push(`${file}: ${error}`) }
  }
  if (!read && !unread.length) return { kind: 'empty', window, root } as const
  const goal = await goals(join(masc, 'goal_events.jsonl'))
  const webhook = await webhooks(join(masc, 'lane-webhook-inbound.sqlite3'))
  const arrivals = { goals: goal.failure ? undefined : goal.rows, webhook: webhook.rows }
  const partial = unread.length > 0 || !!goal.failure || !!webhook.failure
  return { kind: 'report', days, window, seconds, read, outside, unread, goal, webhook, partial,
    ...measure(stores, arrivals, seconds, start) } as const
}

type Report = Extract<Awaited<ReturnType<typeof readReport>>, { kind: 'report' }>
function printReport(r: Report) {
  const { log } = console
  const range = r.days.length ? `${r.days[0].date} .. ${r.days.at(-1)!.date}` : 'unreadable'
  log(`passage records: ${range}, window ${r.window}`)
  log(`lines in the window: ${r.read}, of events outside the three stores: ${r.outside}`)
  log(`a head counts once it stands longer than ${r.seconds}s`)
  log(`passage lines unread: ${r.unread.length}`)
  for (const note of r.unread.slice(0, 5)) log(`  ${note}`)
  log(`Goal ledger rows: ${r.goal.rows.size} placed, ${r.goal.notJson} not a JSON object, ${r.goal.noIdentity} with no event_id or zoned ts`)
  if (r.goal.failure) log(`Goal ledger unreadable, Goal rows are not all placed: ${r.goal.failure}`)
  if (r.webhook.failure) log(`webhook store unreadable, webhook rows are not placed: ${r.webhook.failure}`)
  else if (r.webhook.oldest) {
    const { at, place } = r.webhook.oldest
    log(`webhook store now: row ${place} waiting since ${iso(at)}, ${Math.round(Date.now() / 1000 - at)}s`)
  } else log('webhook store now: no row waiting')

  const untimed = { tasks: 'Task outbox rows keep no arrival time', unread: 'its store could not be read',
    unplaced: 'the head has no row in its store' }
  const span = (e: Event) => `${e.store} ${e.id}  ${iso(e.first)} .. ${iso(e.last)}`
  log(`\nrule 1, heads that stood with a refusal: ${r.heads.length}`)
  for (const { event, refusals, behind } of r.heads) {
    log(`  ${span(event)}  ${Math.round(event.last - event.first)}s in ${event.rounds.size} rounds`)
    if (refusals.some(r => r.rounds.has(event.last)))
      log('    its last round refused it: it may still stand, and rows behind it may have no line yet')
    for (const r of refusals)
      log(`    rule 2, ${r.receiver.label} refused on cable ${r.cable} in ${r.rounds.size} rounds: ${r.detail.trim().replace(/\s+/g, ' ')}`)
    if (typeof behind === 'string') log(`    rule 3, not timed: ${untimed[behind]}`)
    else {
      log(`    rule 3, late behind it: ${behind.length}`)
      for (const row of behind) log(`      ${row.event.id} -> ${row.receivers.join(', ')}: ${Math.round(row.seconds)}s`)
    }
  }
  log(`rule 3, events late behind a head, each counted once: ${r.lateBehind}`)
  log(`heads that repeated with no refusal: ${r.repeated.length}`)
  for (const event of r.repeated) log(`  ${span(event)} in ${event.rounds.size} rounds`)
  log(`rule 5, late with no head before it: ${r.lateWithoutHead.length}`)
  if (r.unplaced) log(`  heads with no row in their store: ${r.unplaced}; rows that waited behind them may be listed here`)
  for (const { event, arrival, seconds } of r.lateWithoutHead)
    log(`  ${event.store} ${event.id}  arrived ${iso(arrival.at)}, first line ${iso(event.first)}: ${Math.round(seconds)}s`)
  for (const [store, count] of r.unlinked)
    log(`${store} events with no row in their store: ${count}`)
}

if (import.meta.main) {
  try {
    const result = await readReport(process.argv.slice(2))
    switch (result.kind) {
      case 'help': console.log(usage); break
      case 'empty':
        console.error(`no passage records under ${result.root} for ${result.window}`)
        process.exitCode = 2
        break
      case 'report':
        printReport(result)
        if (result.partial) {
          console.error('an input could not be read whole: the report is partial')
          process.exitCode = 1
        }
    }
  } catch (error) {
    console.error(error instanceof Error ? error.message : error)
    console.error(usage)
    process.exitCode = 2
  }
}
