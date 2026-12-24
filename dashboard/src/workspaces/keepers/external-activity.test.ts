import { describe, expect, it } from 'vitest'
import { decodeActivity, decodeLatest } from './external-activity'
import { eventStatus } from './connector-timeline-event'
import { receiptRow, timelineOptions } from './connector-timeline-model'

const incoming = {
  id: 'e'.repeat(64), ts: 360, keeper: 'atelier', service: 'slack', kind: 'ambient',
  state: 'received', label: 'release', installation: null, http_status: null,
}
const webhook = {
  id: 'd'.repeat(64), ts: 340, keeper: null, service: 'webhook', kind: 'webhook_out',
  state: 'unconfirmed', label: 'deploy', installation: 'builds', http_status: 503,
}
const decode = (entries: unknown[], next: unknown = null) =>
  decodeActivity({ schema: 'masc.external_activity.v1', entries, next })

describe('External activity contract', () => {
  it('limits file delivery counts and identifiers to valid outbound activity', () => {
    const group = { state: 'confirmed', required: true, count: 1 }
    const post = { ...incoming, kind: 'post', state: 'confirmed', uploads: [group] }
    expect(decode([post]).entries[0]).toMatchObject({ uploads: { total: 1, counts: { confirmed: 1 } } })
    for (const input of [incoming, webhook, { ...post, service: 'telegram' }]) {
      expect(() => decode([{ ...input, uploads: [group] }])).toThrow()
    }
    for (const uploads of [null, [], [null], [{ ...group, count: 0 }], [{ ...group, count: 0.5 }],
      [{ ...group, count: Number.MAX_SAFE_INTEGER }, group], [{ ...group, required: 0 }],
      [{ ...group, state: 'received' }], [{ ...group, remote_ids: [] }],
      [{ ...group, count: 2, remote_ids: ['F1', 'F1'] }], [{ ...group, remote_ids: ['F2', 'F3'] }],
      [{ ...group, remote_ids: ['https://files.invalid/path'] }], [{ ...group, remote_ids: [' F1 '] }],
      [{ ...group, state: 'unconfirmed', remote_ids: ['F3'] }]]) {
      expect(() => decode([{ ...post, uploads }])).toThrow()
    }
    for (const ids of [['18446744073709551616'], [123], ['0'], ['1', '2'], ['F1']]) {
      expect(() => decode([{ ...post, service: 'discord', uploads: [{ ...group, remote_ids: ids }] }])).toThrow()
    }
  })

  it('distinguishes unreadable batches from absent or valid upload reports', () => {
    const post = { ...incoming, kind: 'post', state: 'confirmed' }
    const broken = { ...post, uploads_unreadable: true }
    const row = receiptRow(decode([broken]).entries[0]!)
    expect(row.receipt).toMatchObject({ state: 'confirmed', uploadsUnreadable: true })
    expect(row.outcome).toBe('unsettled')
    expect(eventStatus(row)).toBe('본문 확인 · 첨부 기록을 읽지 못했습니다')
    expect(receiptRow(decode([post]).entries[0]!).outcome).toBe('succeeded')
    expect(receiptRow(decode([{ ...broken, state: 'not_sent' }]).entries[0]!).outcome).toBe('failed')
    for (const input of [incoming, webhook, { ...post, service: 'telegram' }]) {
      expect(() => decode([{ ...input, uploads_unreadable: true }])).toThrow()
    }
    for (const flag of [false, null, 'private.pdf', 1]) {
      expect(() => decode([{ ...post, uploads_unreadable: flag }])).toThrow()
    }
    const group = { count: 1, required: true, state: 'confirmed' }
    expect(() => decode([{ ...broken, uploads: [group] }])).toThrow()
  })

  it('does not mistake a truncated page or conflicting outcomes for a complete summary', () => {
    const latest = { schema: 'masc.external_activity.latest.v1', entries: [incoming, webhook], next: null }
    expect(decodeLatest(latest).map(row => row.id)).toEqual([incoming.id, webhook.id])
    expect(() => decodeLatest({ ...latest, next: webhook.id })).toThrow()
    expect(() => decodeLatest({ ...latest, schema: 'masc.external_activity.v1' })).toThrow()
    expect(() => decodeActivity(latest)).toThrow()
    expect(() => decodeLatest({ ...latest, entries: [incoming, { ...incoming, id: webhook.id }] })).toThrow()
    expect(() => decodeLatest({ ...latest, entries: [webhook, incoming] })).toThrow()
    expect(() => decodeLatest({ ...latest, entries: [{ ...incoming, state: 'confirmed' }] })).toThrow()
  })


  it('keeps only the projected fields and separates channel, direction, operation and status', () => {
    const rows = decode([
      { ...incoming, label: '\u001b[31mrelease\u202e', body: 'not part of this projection' },
      webhook,
      { ...incoming, id: 'c'.repeat(64), ts: 300, kind: 'post', state: 'not_sent', service: 'discord' },
    ]).entries.map(receiptRow)
    expect(JSON.stringify(rows)).not.toContain('not part')
    expect(rows[0]?.receipt.label).toBe('release')
    expect(timelineOptions(rows, {}).directions).toEqual({ in: 1, out: 2, tool: 0, patch: 0, decision: 0, change: 0 })
    expect(timelineOptions(rows, { query: '슬랙', flow: 'in' }).results).toEqual([rows[0]])
    expect(timelineOptions(rows, { query: '웹훅', outcome: 'unsettled' }).results).toEqual([rows[1]])
    expect(timelineOptions(rows, { query: 'HTTP 503', keepers: ['atelier'] }).results).toEqual([])
    expect(timelineOptions(rows, { query: '디스코드', outcome: 'failed' }).results).toEqual([rows[2]])
    expect(timelineOptions(rows, { services: ['slack'], flow: 'out' }).directions).toEqual({ in: 1, out: 0, tool: 0, patch: 0, decision: 0, change: 0 })
    expect(timelineOptions(rows, { services: ['webhook'], tool: 'receipt:webhook_out' }).results).toEqual([rows[1]])
  })

  it('keeps the rest of the page and its cursor when a channel has no displayable name', () => {
    const page = decode([{ ...incoming, label: ' \u200f ' }, webhook], webhook.id)
    expect(page.entries.map(entry => entry.label)).toEqual([null, 'deploy'])
    expect(page.next).toBe(webhook.id)
    expect(() => decode([{ ...incoming, label: 1 }])).toThrow()
    expect(() => decode([{ ...webhook, label: '\u200f' }])).toThrow()
    expect(() => decode([{ ...webhook, installation: '\u200f' }])).toThrow()
  })

  it('keeps observed workspace and server identities without inventing them for unscoped records', () => {
    const rows = decode([
      { ...incoming, tenant_id: 'T1' },
      { ...incoming, service: 'discord', id: '2'.repeat(64), tenant_id: '12345' },
      { ...incoming, id: '3'.repeat(64) },
    ]).entries
    expect(rows.map(row => row.service === 'webhook' ? undefined : row.tenantId)).toEqual(['T1', '12345', null])
    expect(() => decode([{ ...webhook, tenant_id: 'T1' }])).toThrow()
    expect(() => decode([{ ...incoming, service: 'telegram', tenant_id: 'T1' }])).toThrow()
    expect(() => decode([{ ...incoming, tenant_id: 1 }])).toThrow()
    const mixed = decode([{ ...incoming, tenant_id: 'T\u202e1' }, webhook], webhook.id)
    expect(mixed.entries[0]).toMatchObject({ tenantId: null })
    expect(mixed.next).toEqual(webhook.id)
  })

  it('reads who said what as one plain line and finds the row by it', () => {
    const shown = { status: 'shown', author: 'Mina', author_id: 'U1', text: 'hello', truncated: false, writer: 'sender' }
    const rows = decode([
      { ...incoming, message: { ...shown, truncated: true,
        text: '*배포* <https://github.com/a/b|PR>\n\u202e&lt;확인&gt; 부탁해요' } },
      { ...incoming, id: 'd'.repeat(64), ts: 350, service: 'discord',
        message: { ...shown, author: null, author_id: '42', text: '**a** &lt;b&gt;' } },
      { ...incoming, id: 'c'.repeat(64), ts: 340, message: { ...shown, author: ' \u200f ', author_id: null, text: '\u3164\u200b' } },
      { ...incoming, id: 'b'.repeat(64), ts: 330, message: { status: 'missing' } },
      { ...incoming, id: 'a'.repeat(64), ts: 320 },
      { ...incoming, id: '9'.repeat(64), ts: 310, service: 'discord',
        message: { ...shown, author: '\u3164\u200b', text: '배포 확인 \u001b]그리고 \u001b[2;31m지워줘\u001b[0m \u001b[please' } },
      { ...incoming, id: '8'.repeat(64), ts: 300, kind: 'reply', state: 'confirmed', message: { status: 'withheld' } },
    ]).entries.map(receiptRow)
    expect(rows.map(row => row.receipt.service === 'webhook' ? undefined : row.receipt.message)).toEqual([
      { status: 'shown', author: 'Mina', authorId: 'U1', text: '배포 PR <확인> 부탁해요', truncated: true, writer: 'sender' },
      { status: 'shown', author: '42', authorId: '42', text: '**a** &lt;b&gt;', truncated: false, writer: 'sender' },
      { status: 'shown', author: null, authorId: null, text: '', truncated: false, writer: 'sender' },
      { status: 'missing' }, undefined,
      { status: 'shown', author: 'U1', authorId: 'U1', text: '배포 확인 ]그리고 지워줘 [please', truncated: false, writer: 'sender' },
      { status: 'withheld' },
    ])
    expect(timelineOptions(rows, { query: '확인> 부탁' }).results).toEqual([rows[0]])
    expect(timelineOptions(rows, { query: 'mina' }).results).toEqual([rows[0]])
    for (const message of [null, 'text', { status: 'other' }, { ...shown, text: 1 }, { ...shown, author: 1 },
      { ...shown, truncated: undefined }, { ...shown, writer: undefined }, { ...shown, writer: 'someone' }])
      expect(() => decode([{ ...incoming, message }])).toThrow()
    expect(() => decode([{ ...webhook, message: shown }])).toThrow()
  })

  it('reads the files a post sent and finds the row by a file name', () => {
    const post = { ...incoming, kind: 'post', state: 'confirmed', service: 'discord' }
    const shown = { status: 'shown', author: null, author_id: null, text: '', truncated: false, writer: 'keeper' }
    const rows = decode([
      { ...post, message: { ...shown, attachments: [
        { name: 'score.mid', media_type: 'audio/midi', bytes: 14 },
        { name: ' \u200f ', media_type: null, bytes: null },
      ] } },
      { ...post, id: 'd'.repeat(64), ts: 350, message: { ...shown, attachments: [] } },
      { ...post, id: 'c'.repeat(64), ts: 340, kind: 'reply', message: { ...shown, text: '답' } },
    ]).entries.map(receiptRow)
    expect(rows.map(row => row.receipt.service === 'webhook' ? undefined : row.receipt.message)).toEqual([
      { status: 'shown', author: null, authorId: null, text: '', truncated: false, writer: 'keeper', files: [
        { name: 'score.mid', mediaType: 'audio/midi', bytes: 14 },
        { name: null, mediaType: null, bytes: null },
      ] },
      { status: 'shown', author: null, authorId: null, text: '', truncated: false, writer: 'keeper', files: [] },
      { status: 'shown', author: null, authorId: null, text: '답', truncated: false, writer: 'keeper' },
    ])
    expect(rows[2]?.receipt.service !== 'webhook' && rows[2]?.receipt.message).not.toHaveProperty('files')
    expect(timelineOptions(rows, { query: 'score.mid' }).results).toEqual([rows[0]])
    for (const attachments of ['score.mid', [null], [{ name: 1, media_type: null, bytes: null }],
      [{ name: 'a', media_type: 1, bytes: null }], [{ name: 'a', media_type: null, bytes: -1 }],
      [{ name: 'a', media_type: null, bytes: 1.5 }]]) {
      expect(() => decode([{ ...post, message: { ...shown, attachments } }])).toThrow()
    }
  })

  it('requires a valid source, scope and receipt outcome', () => {
    for (const invalid of [
      { ...incoming, service: 'mystery' }, { ...incoming, keeper: null }, { ...incoming, id: 'broken' },
      { ...incoming, ts: -1 }, { ...incoming, ts: Infinity }, { ...incoming, state: 'confirmed' },
      { ...incoming, http_status: 200 }, { ...incoming, installation: 'unknown' },
      { ...webhook, installation: null }, { ...webhook, kind: 'webhook_in' },
      { ...webhook, state: 'confirmed' }, { ...webhook, http_status: 201 },
      { ...webhook, http_status: 701 }, { ...webhook, state: 'not_sent' },
    ]) expect(() => decode([invalid])).toThrow()
    expect(() => decode([{ ...webhook, state: 'not_sent', http_status: null }])).not.toThrow()
    expect(() => decode([{ ...webhook, kind: 'webhook_in', state: 'received', http_status: null }])).not.toThrow()
  })

  it('tells an arrival that rang no cable from one that was handed on', () => {
    const arrival = { ...webhook, kind: 'webhook_in', state: 'received', http_status: null }
    const rows = decode([{ ...arrival, kept: true }, { ...arrival, id: 'c'.repeat(64), ts: 330 }]).entries.map(receiptRow)
    expect(rows.map(eventStatus)).toEqual(['넘기지 않음', '수신됨'])
    // It arrived as it should: not a failure, and still an inbound row.
    expect(rows.map(row => [row.flow, row.outcome])).toEqual([['in', 'succeeded'], ['in', 'succeeded']])
    expect(timelineOptions(rows, { query: '넘기지 않음' }).results).toEqual([rows[0]])
    for (const invalid of [{ ...arrival, kept: false }, { ...webhook, kept: true }, { ...incoming, kept: true }]) {
      expect(() => decode([invalid])).toThrow()
    }
  })

  it('rejects duplicate rows, oversized pages, and cursors that cannot continue this response', () => {
    expect(() => decode([incoming, incoming])).toThrow()
    expect(() => decode([], incoming.id)).toThrow()
    expect(() => decode([incoming, webhook], incoming.id)).toThrow()
    expect(() => decode([webhook, incoming])).toThrow()
    const tooMany = Array.from({ length: 101 }, (_, i) => ({ ...incoming, ts: 200 - i, id: i.toString(16).padStart(64, '0') }))
    expect(() => decode(tooMany)).toThrow()
    expect(decode([incoming, webhook], webhook.id).next).toEqual(webhook.id)
  })

  it('decodes webhook receipt_id, closed diagnostic detail codes, and rejected inbound attempts', () => {
    const eventId = 'webhook:' + 'f'.repeat(64)
    const rows = decode([
      {
        ...webhook,
        id: '1'.repeat(64),
        ts: 420,
        kind: 'webhook_rejected',
        state: 'rejected',
        http_status: 401,
        receipt_id: null,
        detail: 'signature_invalid',
      },
      {
        ...webhook,
        id: '2'.repeat(64),
        ts: 410,
        kind: 'webhook_in',
        state: 'received',
        http_status: null,
        receipt_id: eventId,
        detail: null,
      },
      {
        ...webhook,
        id: '3'.repeat(64),
        ts: 400,
        kind: 'webhook_out',
        state: 'unconfirmed',
        http_status: null,
        receipt_id: null,
        detail: 'timeout',
      },
    ]).entries.map(receiptRow)

    expect(rows[0]?.flow).toBe('in')
    expect(rows[0]?.outcome).toBe('failed')
    expect(rows[0]?.receipt.service === 'webhook' && rows[0].receipt.detail).toBe('signature_invalid')
    expect(rows[1]?.receipt.service === 'webhook' && rows[1].receipt.receiptId).toBe(eventId)
    expect(timelineOptions(rows, { query: '서명 불일치' }).results).toEqual([rows[0]])
    expect(timelineOptions(rows, { query: '시간 초과' }).results).toEqual([rows[2]])

    // Rejects non-webhook receipt_id or unknown detail codes.
    expect(() => decode([{ ...webhook, detail: 'freeform error text' }])).toThrow()
    expect(() => decode([{ ...webhook, kind: 'webhook_in', state: 'received', http_status: null, receipt_id: 'bad-id' }])).toThrow()
    expect(() => decode([{ ...webhook, kind: 'webhook_rejected', state: 'rejected', http_status: 200 }])).toThrow()
  })
})
