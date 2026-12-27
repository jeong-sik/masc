import { createHash } from 'node:crypto'
import { describe, expect, it } from 'vitest'
import { buildCalendarExample, calendarManifest } from './patchbay-google-calendar'

const account = 'viewer@example.test'
const target = 'https://hooks.example.test/api/v1/lane-webhooks/webhook/google-calendar'
const events = 'https://www.googleapis.com/calendar/v3/calendars/primary/events'
const position = 'masc_calendar_position'

type Reply = { readonly status: number; readonly body: unknown }
type Options = {
  readonly method: 'get' | 'post'
  readonly headers: { readonly Authorization: string; readonly 'Idempotency-Key'?: string }
  readonly muteHttpExceptions: boolean
  readonly followRedirects: boolean
  readonly payload?: string
}

const page = (fields: Record<string, unknown>): Reply =>
  ({ status: 200, body: { kind: 'calendar#events', ...fields } })
const retained = { status: 202, body: { state: 'retained' } }
const replay = { status: 202, body: { state: 'already_retained' } }
const expired = { status: 410, body: { error: { code: 410 } } }

// Execute the same source copied from the wizard. Both HTTP destinations are local stand-ins.
function project(url = target, installation = 'webhook', binding = 'google-calendar') {
  const properties = new Map<string, string>()
  const secrets = new Map([['MASC_WEBHOOK_TOKEN', 'masc-fixture']])
  const replies: Reply[] = []
  const calls: { url: string; options: Options }[] = []
  const timers: { name: string; minutes: number }[] = []
  let seq = 0
  let locked = false
  const services = {
    ScriptApp: {
      getOAuthToken: () => 'google-fixture',
      EventType: { CLOCK: 'CLOCK' },
      getProjectTriggers: () => timers.map(t => ({
        getHandlerFunction: () => t.name, getEventType: () => 'CLOCK',
      })),
      newTrigger: (name: string) => ({
        timeBased: () => ({ everyMinutes: (minutes: number) => ({
          create: () => { timers.push({ name, minutes }) },
        }) }),
      }),
    },
    Session: { getEffectiveUser: () => ({ getEmail: () => account }) },
    Utilities: {
      getUuid: () => `batch-${++seq}`,
      Charset: { UTF_8: 'utf8' },
      DigestAlgorithm: { SHA_256: 'sha256' },
      computeDigest: (algorithm: string, text: string, encoding: BufferEncoding) =>
        new Int8Array(createHash(algorithm).update(text, encoding).digest()),
      base64EncodeWebSafe: (bytes: Int8Array) => Buffer.from(bytes).toString('base64url'),
    },
    LockService: { getUserLock: () => ({
      tryLock: () => {
        if (locked) return false
        locked = true
        return true
      },
      releaseLock: () => { locked = false },
    }) },
    PropertiesService: {
      getScriptProperties: () => ({ getProperty: (key: string) => secrets.get(key) ?? null }),
      getUserProperties: () => ({
        getProperty: (key: string) => properties.get(key) ?? null,
        setProperty: (key: string, value: string) => properties.set(key, value),
      }),
    },
    UrlFetchApp: {
      fetch: (url: string, options: Options) => {
        calls.push({ url, options })
        const response = replies.shift()
        if (!response) throw new Error('missing HTTP response')
        // Bearer ingress uses the first ID header before the body. Our stand-in
        // proxy assigns a different request ID to every attempt.
        if (response === retained || response === replay) {
          const delivery = options.headers['Idempotency-Key'] ?? `proxy-${calls.length}`
          const name = JSON.stringify(['lane-webhook-named-v1', installation, binding, delivery])
          const event_id = 'webhook:' + createHash('sha256').update(name).digest('hex')
          const state = response === retained ? 'retained' : 'already_retained'
          return { getResponseCode: () => 202, getContentText: () => JSON.stringify({ event_id, state }) }
        }
        return { getResponseCode: () => response.status, getContentText: () => JSON.stringify(response.body) }
      },
    },
  }
  const load = new Function(...Object.keys(services),
    `${buildCalendarExample(url, installation, binding)}\nreturn { installCalendarEvents, checkCalendarEvents, receiptId_ }`)
  const script = load(...Object.values(services)) as {
    installCalendarEvents: () => void; checkCalendarEvents: () => void; receiptId_: (id: string) => string
  }
  const reads = () => calls.filter(c => c.options.method === 'get').map(c => new URL(c.url))
  const writes = () => calls.filter(c => c.options.method === 'post').map(c => c.options.payload)
  return {
    install: script.installCalendarEvents, run: script.checkCalendarEvents, receiptId: script.receiptId_,
    calls, reads, writes, timers, properties, secrets, replies,
    bodies: () => writes().map(raw => JSON.parse(raw ?? '') as Record<string, unknown>),
    lock: () => { locked = true }, locked: () => locked,
  }
}

describe('Calendar changes sent to a Bearer webhook', () => {
  it('matches the server wire examples from test_webhook_protocol.ml for signed bytes and Unicode', () => {
    expect(project(target, 'radio', 'script_review').receiptId('d1'))
      .toBe('webhook:57a02dd98410f7482314191d8346f15c4a927a3332b6443f272a0fffac85ca1a')
    expect(project(target, '거실 카메라', 'changes').receiptId('d1'))
      .toBe('webhook:40788653aa2bc89c992758acca9df65732fb6544d7fc5cd713a51414de5ac64b')
  })

  it('establishes a paginated baseline without announcing old events, then identifies changes by account and event', () => {
    const p = project()
    p.replies.push(
      page({ items: [{ id: 'old' }], nextPageToken: 'first+page' }),
      page({ items: [{ id: 'also-old' }], nextSyncToken: 'baseline=' }),
    )
    p.install()
    expect(p.writes()).toEqual([])
    expect(p.reads()[1]?.searchParams.get('pageToken')).toBe('first+page')
    const start = { date: '2026-12-27' }
    const end = { date: '2026-12-29' }
    const original = { dateTime: '2026-12-28T09:00:00+09:00', timeZone: 'Asia/Seoul' }
    p.replies.push(
      page({
        items: [{
          id: 'day', status: 'confirmed', start, end, htmlLink: 'https://calendar.google.com/event?eid=day',
          summary: 'private title', description: 'meeting notes', attendees: [{ email: 'another@example.test' }],
          location: 'office', conferenceData: { conferenceId: 'call' },
        }],
        nextPageToken: 'another/page',
      }),
      retained,
      page({ items: [
        { id: 'one-occurrence', status: 'cancelled', recurringEventId: 'series', originalStartTime: original },
        { id: 'only-an-id' },
      ], nextSyncToken: 'next' }),
      retained, retained,
    )
    p.run()
    expect(p.reads().map(r => [r.searchParams.get('syncToken'), r.searchParams.get('pageToken')])).toEqual([
      [null, null], [null, 'first+page'], ['baseline=', null], ['baseline=', 'another/page'],
    ])
    const details = p.bodies()
    expect(details.map(d => d.detail)).toEqual([
      { calendar_id: account, event_id: 'day', status: 'confirmed', start, end, event_url: 'https://calendar.google.com/event?eid=day' },
      { calendar_id: account, event_id: 'one-occurrence', status: 'cancelled', recurring_event_id: 'series', original_start: original },
      { calendar_id: account, event_id: 'only-an-id' },
    ])
    expect(new Set(details.map(d => d.id)).size).toBe(3)
    for (const d of details) expect(d).toMatchObject({ account, kind: 'calendar_event_changed' })
    for (const { url, options } of p.calls) {
      expect(options.followRedirects).toBe(false)
      expect(options.muteHttpExceptions).toBe(true)
      if (options.method === 'get') {
        const request = new URL(url)
        expect(request.origin + request.pathname).toBe(events)
        expect(request.searchParams.get('showDeleted')).toBe('true')
        expect(request.searchParams.get('fields')).not.toMatch(/summary|description|attendees|location|conferenceData/)
        expect(options.headers.Authorization).toBe('Bearer google-fixture')
      } else {
        expect(url).toBe(target)
        expect(options.headers.Authorization).toBe('Bearer masc-fixture')
        expect(options.headers['Idempotency-Key']).toBe((JSON.parse(options.payload ?? '') as { id: string }).id)
      }
    }
    p.replies.push(page({ nextSyncToken: 'new-empty' }))
    p.install()
    expect(p.reads().at(-1)?.searchParams.get('syncToken')).toBe('next')
    expect(p.timers).toEqual([{ name: 'checkCalendarEvents', minutes: 5 }])
  })

  it('replays only the unfinished page with identical delivery IDs and bytes', () => {
    const p = project()
    const last = page({ items: [{ id: 'two' }, { id: 'three' }], nextSyncToken: 'done' })
    p.replies.push(page({ nextSyncToken: 'prior' }))
    p.install()
    p.replies.push(page({ items: [{ id: 'one' }], nextPageToken: 'part-2' }),
      retained, last, retained, { status: 503, body: {} })
    expect(p.run).toThrow(/503/)
    expect(p.locked()).toBe(false)
    p.replies.push(last, replay)
    p.run()
    expect(p.reads().at(-1)?.searchParams.get('pageToken')).toBe('part-2')
    expect(p.reads().at(-1)?.searchParams.get('syncToken')).toBe('prior')
    expect(p.writes()[3]).toBe(p.writes()[2])
    expect(p.writes()).toHaveLength(4)
    p.replies.push(page({ nextSyncToken: 'all-done' }))
    p.run()
    expect(p.reads().at(-1)?.searchParams.get('syncToken')).toBe('done')
  })

  it('reaches the last change when each run can confirm just one, even after reordering', () => {
    const p = project()
    const items = [{ id: 'a' }, { id: 'b' }, { id: 'c' }]
    const interrupted = { status: 503, body: {} }
    p.replies.push(page({ nextSyncToken: 'start' }))
    p.install()
    p.replies.push(page({ items, nextSyncToken: 'done' }), retained, interrupted)
    expect(p.run).toThrow(/503/)
    p.replies.push(page({ items: [...items].reverse(), nextSyncToken: 'done' }), retained, interrupted)
    expect(p.run).toThrow(/503/)
    p.replies.push(page({ items, nextSyncToken: 'done' }), retained)
    p.run()
    expect(p.bodies().map(b => b.detail)).toEqual(['a', 'b', 'c', 'b', 'b'].map(event_id =>
      ({ event_id, calendar_id: account })))
    p.replies.push(page({ nextSyncToken: 'later' }))
    p.run()
    expect(p.reads().at(-1)?.searchParams.get('syncToken')).toBe('done')
  })

  it('reports a gap before replacing an expired cursor, without sending the new baseline', () => {
    const p = project()
    p.replies.push(page({ nextSyncToken: 'old' }))
    p.install()
    const old = p.properties.get(position)
    p.replies.push(expired, { status: 202, body: { state: 'retained' } })
    expect(p.run).toThrow()
    expect(p.properties.get(position)).toBe(old)
    p.replies.push(expired, replay, page({ items: [{ id: 'existing' }], nextSyncToken: 'new' }))
    p.run()
    expect(p.bodies()).toEqual([expect.objectContaining({ kind: 'calendar_sync_reset' }), p.bodies()[0]])
    expect(p.reads().at(-1)?.searchParams.has('syncToken')).toBe(false)
    p.replies.push(page({ nextSyncToken: 'last' }))
    p.run()
    expect(p.reads().at(-1)?.searchParams.get('syncToken')).toBe('new')
  })

  it.each([
    [page({ items: [{ id: 'event' }] })],
    [page({ nextPageToken: 'next', nextSyncToken: 'done' })],
    [page({ items: [{}], nextSyncToken: 'done' })],
    [{ status: 403, body: {} }],
  ])('does not advance an incomplete or refused result %#', (answer) => {
    const p = project()
    p.replies.push(page({ nextSyncToken: 'prior' }))
    p.install()
    const old = p.properties.get(position)
    p.replies.push(answer)
    expect(p.run).toThrow()
    expect(p.properties.get(position)).toBe(old)
    expect(p.locked()).toBe(false)
  })

  it('refuses to follow a redirect or accept a non-receipt as a stored change', () => {
    const p = project()
    p.replies.push(page({ nextSyncToken: 'prior' }))
    p.install()
    const old = p.properties.get(position)
    for (const response of [
      { status: 302, body: {} }, { status: 200, body: 'login' },
      { status: 202, body: { state: 'retained', event_id: 'x' } },
      { status: 202, body: { state: 'retained', event_id: p.receiptId('a-different-delivery') } },
    ]) {
      p.replies.push(page({ items: [{ id: 'a' }], nextSyncToken: 'done' }), response)
      expect(p.run).toThrow()
      expect(p.properties.get(position)).toBe(old)
    }
  })

  it('does not fetch or schedule without the project token, a public protocol and an available lock', () => {
    const p = project()
    p.secrets.clear()
    expect(p.install).toThrow()
    const local = project('http://127.0.0.1/hook')
    expect(local.install).toThrow()
    const busy = project()
    busy.lock()
    busy.run()
    expect(busy.install).toThrow()
    expect(busy.locked()).toBe(true)
    for (const attempt of [p, local, busy]) {
      expect(attempt.calls).toEqual([])
      expect(attempt.timers).toEqual([])
    }
  })

  it('requests read-only calendar events and no mailbox access', () => {
    const manifest = JSON.parse(calendarManifest) as { oauthScopes: string[] }
    expect(manifest.oauthScopes).toContain('https://www.googleapis.com/auth/calendar.events.readonly')
    expect(manifest.oauthScopes.filter(s => /gmail|mail\.google|calendar($|\.)/.test(s)))
      .toEqual(['https://www.googleapis.com/auth/calendar.events.readonly'])
  })
})
