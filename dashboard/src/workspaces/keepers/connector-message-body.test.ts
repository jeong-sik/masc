// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { decodeActivity, type ChatMessage } from './external-activity'
import { MessageBody } from './connector-message-body'
import { ConnectorTimeline } from './connector-timeline'
import { receiptRow } from './connector-timeline-model'
import { streamItems } from './connector-timeline-turns'

const item = (id: number, context: string, fields: Record<string, unknown> = {}) => ({
  id: id.toString(16).padStart(64, '0'), keeper: 'atelier', ts: 1000 - id,
  kind: 'reply', service: 'slack', state: 'confirmed', label: '분석',
  http_status: null, installation: null, tenant_id: 'T123',
  message: {
    status: 'shown', writer: 'keeper', author: null, author_id: null,
    text: '요약 ' + id, truncated: false,
    context: { kind: 'thread', id: context.repeat(64) }, ...fields,
  },
})
const rows = (...entries: unknown[]) =>
  decodeActivity({ schema: 'masc.external_activity.v1', entries, next: null }).entries.map(receiptRow)
function shown(fields: Record<string, unknown>) {
  const row = rows(item(1, 'a', fields))[0]!.receipt
  if (row.service === 'webhook' || row.message?.status !== 'shown') throw new Error('missing message')
  return row.message
}
const chart = {
  t: 'chart', type: 'bar', title: '회수율', xLabel: '분기', labels: ['1분기', '2분기'],
  series: [{ label: '완료', values: [12, 34], color: '#2266cc' }],
}
const table = { t: 'table', head: ['거점', '코드'], rows: [['서울', '001'], ['부산', '002']] }
function body(message: Extract<ChatMessage, { status: 'shown' }>) {
  return render(html`<${MessageBody} message=${message} author="atelier" compact=${false} />`)
}

afterEach(cleanup)

describe('Connector message documents', () => {
  it('keeps visible data searchable even outside the preview and offers a keyboard-readable chart table', () => {
    const blocks = [{ t: 'p', text: '&lt;개요&gt; &amp;lt;' }, chart, table]
    const row = rows(item(1, 'a', { blocks }))[0]!
    expect(row.search).toContain('회수율')
    expect(row.search).toContain('부산')
    const page = body(shown({ blocks }))
    expect(page.getByText('<개요> &lt;')).toBeTruthy()
    const plot = within(page.getByRole('figure', { name: '회수율' }))
    expect(plot.getByTestId('structured-chart').getAttribute('data-chart-type')).toBe('bar')
    fireEvent.click(plot.getByRole('button', { name: '원본 값' }))
    expect(plot.getByRole('table', { name: '회수율 원본 값' })).toBeTruthy()
    expect(plot.getByText('34')).toBeTruthy()
    fireEvent.input(page.getByRole('searchbox', { name: '메시지 표에서 찾기' }), { target: { value: '부산' } })
    const data = within(page.getByRole('table', { name: '메시지 표' }))
    expect(data.getByText('002')).toBeTruthy()
    expect(data.queryByText('001')).toBeNull()
  })

  it('reconstructs only local media, never redirects through an address provided with the record', () => {
    const id = 'att_' + 'f'.repeat(64)
    const file = { id, media_type: 'audio/mpeg', bytes: 8192, name: '답변.mp3' }
    const message = shown({ media: [{ ...file, url: 'https://private.invalid/secret' }, { ...file, id: 'bad' }] })
    expect(message.media).toHaveLength(1)
    expect(message.media![0]).toMatchObject({ url: '/api/v1/attachments/' + id, kind: 'audio', filename: '답변.mp3' })
    const old = shown({ blocks: [
      { t: 'image', url: 'https://example.org/secret?token=private' },
      { t: 'link', url: 'javascript:alert(1)' }, { t: 'trace', args: 'hidden' },
      { ...chart, series: [{ label: 'A', values: [1, null, 2] }] },
    ] })
    expect(old.blocks).toBeUndefined()
    expect(old.text).toBe('요약 1')
  })

  it('keeps negative and extreme bars finite when the vertical maximum is explicit', () => {
    const blocks = [{ ...chart, yMax: -1, series: [
      { label: 'A', values: [-5, -7] },
      { label: 'B', values: [-Number.MAX_VALUE, Number.MAX_VALUE] },
    ] }]
    const page = body(shown({ blocks }))
    const graph = page.getByTestId('structured-chart')
    expect(graph.innerHTML).not.toMatch(/NaN|Infinity/)
    expect(graph.querySelectorAll('.chat-block-chart-dot')).toHaveLength(2)
  })

  it('keeps same-size uploads distinct from the receipts with matching metadata', () => {
    const file = { media_type: 'audio/wav', bytes: 123, name: 'memo.wav' }
    const feed = rows(item(1, 'a', { media: [{ ...file, id: 'att_' + 'f'.repeat(64) }], attachments: [file, file] }))
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    fireEvent.click(page.getByText('전송 기록의 첨부 파일 2개'))
    expect(page.container.querySelectorAll('.ct-record-files .ct-file')).toHaveLength(2)
  })

  it('loads external pictures only after a deliberate choice', () => {
    const page = body(shown({ blocks: [{ t: 'image', label: '지도', url: 'https://example.org/map.png' }] }))
    expect(page.queryByRole('img')).toBeNull()
    fireEvent.click(page.getByRole('button', { name: /외부 이미지 보기/ }))
    expect(page.getByRole('img', { name: '지도' }).getAttribute('referrerpolicy')).toBe('no-referrer')
  })

  it('groups an actual thread, preserving other channels, identities and receipt links', () => {
    const feed = rows(item(1, 'a'), item(2, 'b'), item(3, 'a'),
      { ...item(4, 'a'), keeper: 'other' }, { ...item(5, 'a'), tenant_id: 'T456' })
    expect(streamItems(feed).map(x => x.kind)).toEqual(['chat', 'row', 'row', 'row'])
    expect(streamItems(feed, false)).toHaveLength(5)
    const view = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    expect(view.getByText('요약 1')).toBeTruthy()
    expect(view.queryByText('요약 3')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: /이 스레드의 이전 메시지 1건/ }))
    expect(view.getByText('요약 3')).toBeTruthy()
  })

  it('keeps a channel in order across other conversations and does not group missing records', () => {
    const channel = { context: { id: 'a'.repeat(64), kind: 'conversation' } }
    const feed = rows(item(1, 'a', channel), item(2, 'a', channel), item(3, 'a', { status: 'withheld' }), item(4, 'a', channel))
    const grouped = streamItems(feed)
    expect(grouped.map(x => x.kind)).toEqual(['chat', 'row', 'row'])
    expect(grouped[0]?.kind === 'chat' && grouped[0].rows.length).toBe(2)
  })
})
