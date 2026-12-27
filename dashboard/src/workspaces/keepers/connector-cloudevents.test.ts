// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { decodeActivity, decodeWebhookReceiptEvidence } from './external-activity'
import { onEventClock, receiptRow, timelineOptions } from './connector-timeline-model'
import { rememberedScope, useTimelinePreferences } from './connector-timeline-preferences'
import { ConnectorTimeline } from './connector-timeline'
import { useDeliverySummaries, WebhookReceiptRow } from './connector-webhook-receipt'
import { formatPayloadPreview, WebhookOutput, webhookResult } from './connector-webhook-output'

const key = 'a'.repeat(64)
const source = '/team/orders'
const type = 'studio.order.updated'
const event = { mode: 'structured', source, type, source_key: key, occurred_at: 0 }
const delivery = { first_at: 7200, last_at: 7202, count: 3, cloud_event: event }
const receipt = {
  id: key, service: 'webhook', keeper: null, kind: 'webhook_in', state: 'received', installation: 'studio',
  label: 'orders', http_status: null, ts: delivery.first_at, receipt_id: 'webhook:' + key, delivery,
}
const raw = {
  event_id: receipt.receipt_id, protocol: 'cloudevents_hmac_v1', delivery_id: 'ce:' + key, test_signal: false, run_id: 'webhooks',
  installation_id: 'studio', binding_id: 'orders', output_id: 'cloud_event', body_sha256: key,
  delivery, attempts: [{ number: 3, at: 7202 }, { number: 2, at: 7201 }, { number: 1, at: 7200 }],
  payload: { specversion: '1.0', type, source, id: 'event-1', data: { ok: false, total: 0, eta: null } },
}
const other = {
  ...receipt, ts: 3600, installation: 'lab', id: 'b'.repeat(64), receipt_id: 'webhook:' + 'b'.repeat(64),
  delivery: { first_at: 3600, last_at: 3600, count: 1, cloud_event: { ...event, source_key: 'c'.repeat(64), occurred_at: null } },
}
function rows(...entries: unknown[]) {
  return decodeActivity({ schema: 'masc.external_activity.v1', entries, next: null }).entries.map(receiptRow)
}
function Feed() {
  const prefs = useTimelinePreferences('events')
  return html`<${ConnectorTimeline} sources=${[]} rows=${rows(receipt, other)} preferences=${prefs} renderResult=${() => null} />`
}

afterEach(() => {
  cleanup()
  window.localStorage.removeItem('events')
  vi.unstubAllGlobals()
})

describe('scoped delivery summaries and details', () => {
  it('allows legacy, non-CloudEvents and bounded recent history while rejecting mixed identities and gaps', () => {
    expect(rows({ ...receipt, delivery: undefined })).toHaveLength(1)
    expect(decodeWebhookReceiptEvidence({ ...raw, attempts: undefined, delivery: undefined }).delivery).toBeUndefined()
    expect(decodeWebhookReceiptEvidence({ ...raw, protocol: 'slack_v1', delivery: { ...delivery, cloud_event: undefined } })
      .attempts).toEqual(raw.attempts)
    const attempts = Array.from({ length: 100 }, (_, i) => ({ number: 105 - i, at: 7202 - i }))
    const bounded = decodeWebhookReceiptEvidence({ ...raw, attempts, delivery: { ...delivery, count: 105 } })
    expect(bounded.attempts?.at(-1)?.number).toBe(6)
    expect(decodeWebhookReceiptEvidence(raw).source).toEqual({ kind: 'sender', deliveryId: 'ce:' + key })
    expect(decodeWebhookReceiptEvidence({ ...raw, delivery_id: null }).source).toEqual({ kind: 'unnamed' })
    expect(decodeWebhookReceiptEvidence({ ...raw, delivery_id: null, test_signal: true }).source)
      .toEqual({ kind: 'test_signal' })
    for (const invalid of [
      { ...raw, test_signal: true }, { ...raw, test_signal: undefined }, { ...raw, delivery_id: undefined },
      { ...raw, attempts: [raw.attempts[0], raw.attempts[2]] },
      { ...raw, delivery: { ...delivery, last_at: 7200 } },
      { ...raw, attempts: [...raw.attempts].reverse() },
      { ...raw, attempts: undefined }, { ...raw, protocol: 'github_v1' },
      { ...raw, delivery: { ...delivery, cloud_event: { ...event, mode: 'binary' } } },
    ]) expect(() => decodeWebhookReceiptEvidence(invalid)).toThrow()
    for (const invalid of [
      { ...receipt, receipt_id: null }, { ...receipt, kind: 'webhook_out', state: 'confirmed', http_status: 200 },
      { ...receipt, ts: 4 }, { ...receipt, delivery: { ...delivery, count: 0 } },
      ...[{ occurred_at: Infinity }, { mode: 'batch' }, { source_key: 'wrong' }].map(extra =>
        ({ ...receipt, delivery: { ...delivery, cloud_event: { ...event, ...extra } } })),
    ]) expect(() => rows(invalid)).toThrow()
  })

  it('retains the original cursor order and receipt time, indexing the selected clock including zero', () => {
    const events = rows(receipt, other)
    const byEvent = events.map(onEventClock)
    expect(timelineOptions(events, {}).results[0]?.id).toBe(events[0]?.id)
    expect(timelineOptions(byEvent, {}).results[0]?.id).toBe(events[1]?.id)
    expect(timelineOptions(byEvent, { oldest: true }).results[0]?.instant?.getTime()).toBe(0)
    expect(timelineOptions(byEvent, { hour: new Date(0).getHours() }).results).toEqual([byEvent[0]])
    expect(timelineOptions(events, { query: 'order updated' }).results).toHaveLength(2)
    expect(events[0]?.receipt.ts).toBe(7200)
    expect(byEvent[1]).toBe(events[1])
    expect(() => rows(other, receipt)).toThrow()
  })

  it('links occurrence time to the original receipt and identifies the received clock', async () => {
    const view = render(html`<${Feed} />`)
    fireEvent.change(view.getByLabelText('이벤트 시간 기준'), { target: { value: 'occurred' } })
    const destination = '#/keepers?view=connectors&receipt=' + receipt.id
    const link = await view.findByRole('link', { name: /Webhook · 수신 시각/ })
    expect(link.getAttribute('href')).toBe(destination)
    expect(link.closest('time')?.dateTime).toBe(new Date(0).toISOString())
    expect(link.getAttribute('title')).toContain(new Date(receipt.ts * 1000).toLocaleString('ko-KR'))
  })

  it('remembers a scoped opaque source key and clock but no receipt payload, URL, or arbitrary key', async () => {
    const first = render(html`<${Feed} />`)
    fireEvent.change(first.getByLabelText('이벤트 시간 기준'), { target: { value: 'occurred' } })
    await waitFor(() => expect(first.container.querySelector('.ct-row')?.textContent).toContain('lab'))
    fireEvent.click(first.getByRole('button', { name: /studio \/ orders \/ \/team\/orders 범위만/ }))
    await waitFor(() => expect(first.container.querySelectorAll('.ct-row')).toHaveLength(1))
    const stored = window.localStorage.getItem('events')!
    expect(stored).not.toContain(source)
    expect(stored).not.toContain(type)
    expect(JSON.parse(stored)).toMatchObject({ clock: 'occurred', filters: {
      scopes: [JSON.stringify(['eventSource', 'webhook', key])],
    } })
    expect(rememberedScope(JSON.stringify(['eventSource', 'webhook', source]))).toBeUndefined()
    expect(rememberedScope(JSON.stringify(['eventSource', 'slack', key]))).toBeUndefined()
    first.unmount()
    const next = render(html`<${Feed} />`)
    expect(next.container.querySelectorAll('.ct-row')).toHaveLength(1)
    expect(next.container.querySelector('article time')?.getAttribute('datetime')).toBe(new Date(0).toISOString())
  })

  it('uses verified formats, shows accepted attempts and masks both the display and the copied payload', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    const evidence = decodeWebhookReceiptEvidence({ ...raw, payload: {
      ...raw.payload, source: 'https://example.test/evt?sig=private', data: { ...raw.payload.data, api_key: 'private' },
    } })
    const view = render(html`<${WebhookOutput} evidence=${evidence} className="json" />`)
    expect(view.container.textContent).not.toContain('private')
    expect(view.container.querySelectorAll('.wh-receipts li')).toHaveLength(3)
    expect(Array.from(view.container.querySelectorAll('.ck-fields dd'), el => el.textContent)).toEqual(['false', '0', 'null'])
    fireEvent.click(view.getByRole('button', { name: 'JSON 복사' }))
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1))
    const text = writeText.mock.calls[0]?.[0]
    expect(text).toEqual(view.container.querySelector('.json')?.textContent)
    expect(text).not.toContain('private')
    expect(JSON.parse(text).data.api_key).toBe('[REDACTED]')
    expect(webhookResult({ ...evidence, protocol: 'bearer_v1' })).toBeNull()
  })

  it('masks embedded callbacks recursively, leaving the original object untouched', () => {
    const nested = { response_url: 'private', trigger_id: 'private', response_urls: [{ url: 'private' }] }
    const payload = { ...raw.payload, data: { notices: [{ more: [nested] }] } }
    const { full } = formatPayloadPreview(payload)
    expect(nested.trigger_id).toBe('private')
    expect(full).not.toContain('private')
    expect(JSON.parse(full).data.notices[0].more[0].response_url).toBe('[REDACTED]')
    const rendered = webhookResult(decodeWebhookReceiptEvidence({ ...raw, payload }))
    expect(JSON.stringify(rendered)).not.toContain('private')
  })

  it.each(['timeline', 'logs'])('keeps %s payload visible when a known retry history is unavailable', async surface => {
    const body = JSON.stringify({ ...raw, delivery: undefined, attempts: undefined })
    vi.stubGlobal('fetch', vi.fn(async () => new Response(body, { headers: { 'Content-Type': 'application/json' } })))
    const listed = rows(receipt)[0]!.receipt
    const remember = vi.fn()
    const show = (known: boolean) => html`<${WebhookReceiptRow} remember=${remember}
      receipt=${known ? listed : { ...listed, delivery: undefined }} surface=${surface} expanded=${true} />`
    const view = render(show(true))
    await waitFor(() => expect(view.container.querySelector('.wh-receipt-head')).not.toBeNull())
    expect(view.container.textContent).toContain('총 3회 수신')
    expect(view.getByRole('alert').textContent).toContain('수신 이력')
    view.rerender(show(false))
    expect(view.queryByRole('alert')).toBeNull()
  })

  it.each(['timeline', 'logs'])('raises no alert in %s for a webhook the server no longer keeps', async surface => {
    const open = (status: number, body: unknown) => {
      vi.stubGlobal('fetch', vi.fn(async () =>
        new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })))
      return render(html`<${WebhookReceiptRow} remember=${vi.fn()} surface=${surface} expanded=${true}
        receipt=${rows(receipt)[0]!.receipt} />`)
    }
    const refused = { error: 'refused' }
    const again = { ...raw, delivery: { ...delivery, first_at: 99_000, last_at: 99_000, count: 1 }, attempts: [{ number: 1, at: 99_000 }] }
    const explained: (string | null)[] = []
    for (const [status, body] of [[404, refused], [200, again]] as const) {
      const view = open(status, body)
      const loading = view.getByRole('status').textContent
      await waitFor(() => expect(view.getByRole('status').textContent).not.toBe(loading))
      expect(view.queryByRole('alert')).toBeNull()
      expect(view.container.textContent).toContain(type)
      explained.push(view.getByRole('status').textContent)
      view.unmount()
    }
    expect(explained[0]).toBeTruthy()
    expect(explained[1]).toBe(explained[0])
    await open(400, refused).findByRole('alert')
  })

  it.each(['timeline', 'logs'])('updates one %s receipt and retains only the refreshed summary after close', async surface => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    const body = JSON.stringify({ ...raw, payload: { ...raw.payload,
      data: { order_id: 'BIG', quoted: '9223372036854775807', password: 'BIG', response_url: 'private' },
    } }).replaceAll('"BIG"', '9223372036854775807')
    const fetch = vi.fn(async () => new Response(body, { headers: { 'Content-Type': 'application/json' } }))
    vi.stubGlobal('fetch', fetch)
    const listed = rows({ ...receipt, delivery: { ...delivery, last_at: 7201, count: 2 } })[0]!.receipt
    function List({ expanded, visible }: { expanded: boolean; visible: boolean }) {
      const { latest, remember } = useDeliverySummaries()
      if (!visible || listed.kind !== 'webhook_in') return null
      return html`<${WebhookReceiptRow} remember=${remember}
        receipt=${latest(listed)} surface=${surface} expanded=${expanded} />`
    }
    const show = (expanded: boolean, visible = true) => html`<${List} expanded=${expanded} visible=${visible} />`
    const view = render(show(false))
    expect(view.container.textContent).toContain('총 2회 수신')
    expect(fetch).not.toHaveBeenCalled()
    view.rerender(show(true))
    await waitFor(() => expect(view.container.querySelectorAll('.wh-receipts li')).toHaveLength(3))
    expect(view.container.textContent).not.toContain('총 2회 수신')
    expect(view.container.textContent).toContain('총 3회 수신')
    expect(view.container.querySelector('.ck-fields')?.textContent).toContain('9223372036854775807')
    fireEvent.click(view.getByRole('button', { name: 'JSON 복사' }))
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1))
    const copied = writeText.mock.calls[0]?.[0]
    expect(copied).toContain('"order_id": 9223372036854775807')
    expect(copied).toContain('"quoted": "9223372036854775807"')
    expect(copied).toContain('"password": "[REDACTED]"')
    expect(copied).not.toContain('private')
    view.rerender(show(false, false))
    expect(view.container.textContent).toBe('')
    view.rerender(show(false))
    expect(view.container.textContent).toContain('총 3회 수신')
    expect(view.container.textContent).not.toContain('order_id')
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it('indexes a previously missing occurrence and keeps the payload closed when the row returns', async () => {
    const fetch = vi.fn(async () => new Response(JSON.stringify(raw), { headers: { 'Content-Type': 'application/json' } }))
    vi.stubGlobal('fetch', fetch)
    const view = render(html`<${ConnectorTimeline} sources=${[]} rows=${rows({ ...receipt, delivery: undefined }, other)}
      renderResult=${() => null} />`)
    expect(view.queryByLabelText('이벤트 시간 기준')).toBeNull()
    fireEvent.click(view.container.querySelector('.ct-receipt-toggle')!)
    await waitFor(() => expect(view.getByLabelText('이벤트 시간 기준')).toBeTruthy())
    fireEvent.change(view.getByLabelText('이벤트 시간 기준'), { target: { value: 'occurred' } })
    const search = view.getByLabelText('Keeper, 서비스, 작업 검색')
    fireEvent.change(search, { target: { value: 'no match' } })
    await waitFor(() => expect(view.container.querySelectorAll('article.ct-row')).toHaveLength(0))
    fireEvent.change(search, { target: { value: 'order updated' } })
    await waitFor(() => expect(view.container.querySelectorAll('article.ct-row')).toHaveLength(2))
    expect(view.container.textContent).toContain('총 3회 수신')
    expect(view.container.querySelector('.wh-receipt-head')).toBeNull()
    expect(view.container.querySelectorAll('.ct-ref[title*="/team/orders"]')).toHaveLength(2)
    expect(view.container.querySelectorAll('.ct-row > .ct-line time')[1]?.getAttribute('datetime')).toBe(new Date(0).toISOString())
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it('renders explicit Markdown, patch and opaque bytes without executing an extension or fetching a schema', () => {
    const base = { ...raw.payload, dataschema: 'https://offsite.example/schema' }
    const item = (payload: unknown) => {
      const result = webhookResult({ payload, protocol: 'cloudevents_v1', githubEvent: null })
      return result?.kind === 'list' ? result.items[0] : undefined
    }
    const data = '## Notes\n\n**done**\n\n<img src="https://offsite.example/pixel">'
    expect(item({ ...base, data })?.bodyFormat).toBeUndefined()
    const evidence = decodeWebhookReceiptEvidence({ ...raw, payload: { ...base, datacontenttype: 'text/markdown', data } })
    const view = render(html`<${WebhookOutput} evidence=${evidence} className="json" />`)
    expect(view.getByText('done', { selector: 'strong' })).toBeTruthy()
    expect(view.container.querySelector('img, iframe, a[href]')).toBeNull()
    expect(item({ ...base, datacontenttype: 'text/x-diff', data: '--- a/a.ts\n+++ b/a.ts\n@@ -1 +1 @@\n-old\n+new\n' })
      ?.changes?.files).toHaveLength(1)
    expect(item({ ...base, data_base64: 'AP8=' })).toBeUndefined()
    const { data: _data, ...header } = base
    expect(item({ ...header, data_base64: 'AP8=' })?.excerpt).toContain('2 B')
  })
})

it('combines the remembered columns with occurrence time and resets the comparison viewport', async () => {
  const saved = { compact: false, columns: 'service', scale: 'hour', webhooks: 'all', filters: {} }
  window.localStorage.setItem('events', JSON.stringify(saved))
  const first = render(html`<${Feed} />`)
  expect((first.getByLabelText('열 나누기') as HTMLSelectElement).value).toBe('service')
  expect((first.getByLabelText('시간축 단위') as HTMLSelectElement).value).toBe('hour')
  expect((first.getByLabelText('이벤트 시간 기준') as HTMLSelectElement).value).toBe('received')
  const pane = first.getByRole('region', { name: '시간대별 활동 비교' })
  pane.scrollTop = 400
  pane.scrollLeft = 250
  fireEvent.change(first.getByLabelText('이벤트 시간 기준'), { target: { value: 'occurred' } })
  await waitFor(() => expect(first.container.querySelector('.ct-row')?.textContent).toContain('lab'))
  const rows = first.container.querySelectorAll('.ct-row')
  expect(rows[1]?.querySelector('time')?.dateTime).toBe(new Date(0).toISOString())
  expect(rows[1]?.textContent).toContain('최초 수신')
  expect(rows[1]?.querySelector('.ct-status .ct-settings')?.getAttribute('aria-label')).toBe('웹훅 설정 · studio / orders')
  expect(JSON.parse(window.localStorage.getItem('events')!)).toMatchObject({ ...saved, clock: 'occurred' })
  expect(pane.scrollTop).toBe(0)
  expect(pane.scrollLeft).toBe(0)
  first.unmount()
  const next = render(html`<${Feed} />`)
  expect((next.getByLabelText('이벤트 시간 기준') as HTMLSelectElement).value).toBe('occurred')
  expect((next.getByLabelText('시간축 단위') as HTMLSelectElement).value).toBe('hour')
  expect(next.container.querySelector('.ct-row')?.textContent).toContain('lab')
})
