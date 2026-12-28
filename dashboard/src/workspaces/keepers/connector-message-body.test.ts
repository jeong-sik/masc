// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import * as clipboard from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { decodeActivity, type ChatMessage } from './external-activity'
import { MessageBody } from './connector-message-body'
import { ConnectorTimeline } from './connector-timeline'
import { normalizeActivity, receiptRow } from './connector-timeline-model'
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

afterEach(() => { cleanup(); vi.restoreAllMocks(); vi.unstubAllGlobals(); resetAuthStateForTests() })

describe('Connector message documents', () => {
  it('keeps unavailable attachments visible as text without offering a stale link', () => {
    const message = shown({
      unavailable_media: [
        { name: '회의록.pdf', status: 'read_failed', id: 'private-id', url: 'https://example.org/private' },
        { name: '사진.png', status: 'unavailable' },
        { name: 'not a public status', status: 'raw-store-error' },
        null,
      ],
    })
    const page = body(message)
    expect(page.container.textContent).toContain('회의록.pdf')
    expect(page.container.textContent).toContain('지금 읽을 수 없음')
    expect(page.container.textContent).toContain('사진.png')
    expect(page.container.textContent).toContain('파일을 열 수 없음')
    expect(page.container.textContent).not.toContain('not a public status')
    expect(page.container.innerHTML).not.toContain('private-id')
    expect(page.container.querySelector('a, img, audio, video')).toBeNull()
  })

  it('copies tab-indented code and TSV without hidden controls or lost line breaks', () => {
    const copy = vi.spyOn(clipboard, 'copyToClipboard').mockResolvedValue(false)
    const page = body(shown({ blocks: [
      { t: 'code', text: 'run:\r\n\tmake\u0000 build\r\n' },
      { t: 'code', text: 'a\tb\tc\n1\t\t\u202e3\u007f\n' },
    ] }))
    for (const button of page.getAllByTestId('rich-code-copy-btn')) fireEvent.click(button)
    expect(copy.mock.calls).toEqual([['run:\n\tmake build\n'], ['a\tb\tc\n1\t\t3\n']])
  })

  it('retains the summary when some blocks are malformed and the rest describe different content', () => {
    const blocks = [chart, { t: 'p', text: null }, table, { ...table, rows: [['incomplete']] }]
    const feed = rows(item(1, 'a', { text: '결산 요약', truncated: true, blocks }))
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    fireEvent.click(page.getByRole('button', { name: '목록' }))
    expect(page.getByText('결산 요약…').closest('.ct-message')).toBeTruthy()
    expect(page.queryByRole('figure')).toBeNull()
    fireEvent.click(page.getByRole('button', { name: '차트 · 표 보기' }))
    fireEvent.click(page.getByText('메시지 미리보기'))
    expect(page.getByText('결산 요약…').closest('details')?.open).toBe(true)
    expect(page.getByRole('figure', { name: '회수율' })).toBeTruthy()
    expect(page.getByRole('table', { name: '메시지 표' })).toBeTruthy()
    expect(page.queryByText('incomplete')).toBeNull()
  })

  it('keeps native playback keys with focused controls while a conversation has the timeline cursor', () => {
    const feed = rows(item(1, 'a'), item(2, 'a'), item(3, 'b'))
    const controls = html`<div><audio controls tabIndex=${0} /><video controls tabIndex=${0} /></div>`
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady
      notice=${controls} renderResult=${() => null} />`)
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    fireEvent.keyDown(window, { key: 'Enter', code: 'Enter' })
    const toggle = page.getByRole('button', { name: '스레드 접기' })
    for (const control of [page.container.querySelector('audio')!, page.container.querySelector('video')!, toggle]) {
      control.focus()
      const keys = ['ArrowDown', 'ArrowUp', 'Home', 'End', 'Enter'].map(key => ({ key, code: key }))
      for (const event of [...keys, { key: ' ', code: 'Space' }, { key: 'j', code: 'KeyJ' }, { key: 'k', code: 'KeyK' },
        { key: 'f', code: 'KeyF' }, { key: 'ArrowDown', code: 'ArrowDown', altKey: true }]) {
        expect(fireEvent.keyDown(control, event)).toBe(true)
      }
      expect(toggle.getAttribute('aria-expanded')).toBe('true')
      expect(toggle.closest('[data-kbd-cursor="true"]')).toBeTruthy()
    }
    toggle.blur()
    fireEvent.keyDown(window, { key: ' ', code: 'Space' })
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
  })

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
    expect(plot.queryByRole('combobox')).toBeNull()
    expect(plot.getByText('34')).toBeTruthy()
    fireEvent.input(page.getByRole('searchbox', { name: '메시지 표에서 찾기' }), { target: { value: '부산' } })
    const data = within(page.getByRole('table', { name: '메시지 표' }))
    expect(data.getByText('002')).toBeTruthy()
    expect(data.queryByText('001')).toBeNull()
  })

  it('retains list and callout context around data, including search and text escaping', () => {
    const blocks = [
      { t: 'ul', items: ['첫째 항목', '&lt;img src=invalid&gt;'] },
      { t: 'callout', severity: 'warn', text: '일부 누락 &amp; 보류' },
      { t: 'table', head: [{ v: '상태', muted: true }], rows: [[{ v: '집계 중', muted: true }]] },
      { t: 'callout', severity: 'unknown', text: 'unknown tone' },
      { t: 'ul', items: ['malformed', null] },
    ]
    const entry = rows(item(1, 'a', { blocks }))[0]!
    expect(entry.search).toContain(normalizeActivity('첫째 항목'))
    expect(entry.search).toContain(normalizeActivity('일부 누락 & 보류'))
    expect(entry.search).not.toContain('malformed')
    const page = body(shown({ blocks }))
    expect(page.getAllByRole('listitem').map(x => x.textContent)).toEqual(['첫째 항목', '<img src=invalid>'])
    expect(page.queryByRole('img')).toBeNull()
    expect(page.getByRole('note').textContent).toContain('일부 누락 & 보류')
    expect(page.getByRole('note').getAttribute('data-tone')).toBe('warn')
    expect(page.getByRole('columnheader').getAttribute('data-muted')).toBe('true')
    expect(page.getByText('집계 중').classList.contains('ct-cell-muted')).toBe(true)
    expect(page.queryByText('unknown tone')).toBeNull()
  })

  it('requires a new choice when a refreshed message replaces an external image', () => {
    const photo = (name: string) => shown({ blocks: [
      { t: 'image', url: `https://example.org/${name}.png`, label: name },
    ] })
    const page = body(photo('first'))
    fireEvent.click(page.getByRole('button', { name: /외부 이미지 보기/ }))
    expect(page.getByRole('img', { name: 'first' })).toBeTruthy()
    page.rerender(html`<${MessageBody} message=${photo('second')} author="atelier" compact=${false} />`)
    expect(page.queryByRole('img')).toBeNull()
    fireEvent.click(page.getByRole('button', { name: /외부 이미지 보기/ }))
    expect(page.getByRole('img', { name: 'second' })).toBeTruthy()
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

  it('keeps every bar inside its own date when series share a narrow plot', () => {
    const labels = Array.from({ length: 30 }, (_, day) => String(day + 1))
    const series = Array.from({ length: 6 }, (_, index) => ({
      label: '채널 ' + index,
      values: labels.map((_, day) => (day - 1) * (index + 1)),
    }))
    const graph = body(shown({ blocks: [{ ...chart, labels, series }] })).getByTestId('structured-chart')
    const viewport = within(graph).getByRole('region', { name: chart.title })
    expect(viewport.tabIndex).toBe(0)
    Object.defineProperties(viewport, { clientWidth: { value: 320 }, scrollWidth: { value: 720 } })
    fireEvent.keyDown(viewport, { key: 'End' })
    expect(viewport.scrollLeft).toBe(viewport.scrollWidth - viewport.clientWidth)
    fireEvent.keyDown(viewport, { key: 'Home' })
    expect(viewport.scrollLeft).toBe(0)
    const axis = graph.querySelector('line')!
    const left = Number(axis.getAttribute('x1'))
    const groupWidth = (Number(axis.getAttribute('x2')) - left) / labels.length
    const bars = graph.querySelectorAll('rect')
    expect(bars).toHaveLength(labels.length * series.length)
    labels.forEach((_, day) => {
      let end = left + day * groupWidth
      series.forEach((line, index) => {
        const bar = bars[index * labels.length + day]!
        const x = Number(bar.getAttribute('x'))
        const width = Number(bar.getAttribute('width'))
        expect(x).toBeGreaterThanOrEqual(end)
        expect(width).toBeGreaterThan(0)
        end = x + width
        expect(end).toBeLessThanOrEqual(left + (day + 1) * groupWidth)
        if (line.values[day] === 0) expect(Number(bar.getAttribute('height'))).toBe(0)
      })
    })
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

  it('reads missing chart cells only in the table and keeps them after numeric values in both sort orders', () => {
    const missing = vi.fn()
    const values = new Proxy([12, -7, 0], {
      get(target, key, receiver) {
        if (key === '3') missing()
        return Reflect.get(target, key, receiver)
      },
    })
    const blocks = [{ ...chart, series: [{ label: '완료', values }, { label: '전체', values: [1, 2, 3, 4] }] }]
    const page = body(shown({ blocks }))
    expect(missing).not.toHaveBeenCalled()
    fireEvent.click(page.getByRole('button', { name: '원본 값' }))
    const grid = within(page.getByRole('table'))
    const button = grid.getByRole('button', { name: '완료' })
    const column = () => grid.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[1]?.textContent)
    expect(column()).toEqual(['12', '-7', '0', ''])
    for (let i = 0; i < 2; i++) {
      fireEvent.click(button)
      const descending = button.closest('th')?.getAttribute('aria-sort') === 'descending'
      expect(column()).toEqual(descending ? ['12', '0', '-7', ''] : ['-7', '0', '12', ''])
    }
    fireEvent.input(page.getByRole('searchbox'), { target: { value: '0' } })
    expect(column()).toEqual(['0'])
  })

  it('lets the reader sort one Markdown column numerically without changing the source, search or open message', () => {
    const blocks = [{ t: 'table', head: ['금액', '비율', '코드'], rows: [
      ['1,200', '1.25', '서울 001'], ['950', '1.5', '서울 010'], ['2', '1', '부산 004'],
    ] }]
    const feed = rows(item(1, 'a', { blocks }))
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    fireEvent.click(page.getByRole('button', { name: '목록' }))
    fireEvent.click(page.getByRole('button', { name: '표 보기' }))
    const query = page.getByRole('searchbox', { name: '메시지 표에서 찾기' })
    fireEvent.input(query, { target: { value: '서울' } })
    const choose = page.getByRole('combobox', { name: '메시지 표 숫자 정렬 열' })
    const grid = () => within(page.getByRole('table', { name: '메시지 표' }))
    const amounts = () => grid().getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[0]?.textContent)
    expect(grid().getAllByRole('columnheader').some(h => h.classList.contains('is-num'))).toBe(false)
    choose.focus()
    for (const key of ['ArrowDown', 'ArrowUp', 'Home', 'End', 'Enter', 'j', 'k']) {
      expect(fireEvent.keyDown(choose, { key, code: key })).toBe(true)
    }
    fireEvent.change(choose, { target: { value: '0' } })
    expect(document.activeElement).toBe(choose)
    expect(amounts()).toEqual(['950', '1,200'])
    expect(grid().getAllByRole('columnheader')[0]?.getAttribute('aria-sort')).toBe('ascending')
    fireEvent.click(grid().getByRole('button', { name: '금액' }))
    expect(amounts()).toEqual(['1,200', '950'])
    fireEvent.change(choose, { target: { value: '1' } })
    expect(amounts()).toEqual(['1,200', '950'])
    expect(grid().getAllByRole('columnheader').map(h => h.classList.contains('is-num'))).toEqual([false, true, false])
    fireEvent.input(query, { target: { value: '1,2' } })
    expect(amounts()).toEqual(['1,200'])
    fireEvent.change(choose, { target: { value: '' } })
    expect(amounts()).toEqual(['1,200'])
    fireEvent.input(query, { target: { value: '' } })
    expect(amounts()).toEqual(['1,200', '950', '2'])
    expect(grid().getByText('서울 001')).toBeTruthy()
    expect(page.getByRole('button', { name: '표 접기' }).getAttribute('aria-expanded')).toBe('true')
  })

  it('keeps blanks and unsupported notation last in either direction without changing typed columns', () => {
    const values = ['1,02', '1,234.50', '-1.25', '', '15%', '0.5', '2e1', '9007199254740993']
    const page = body(shown({ blocks: [{ t: 'table', head: ['수치', '수치'],
      rows: values.map((v, i) => [{ v: String(i), num: true }, v]) }] }))
    const choose = page.getByRole('combobox')
    expect(within(choose).getAllByRole('option')).toHaveLength(2)
    fireEvent.change(choose, { target: { value: '1' } })
    const grid = within(page.getByRole('table'))
    const column = () => grid.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[1]?.textContent)
    expect(column()).toEqual(['-1.25', '15%', '0.5', '2e1', '1,234.50', '1,02', '', '9007199254740993'])
    fireEvent.click(grid.getAllByRole('button', { name: '수치' })[1]!)
    expect(column()).toEqual(['1,234.50', '2e1', '0.5', '15%', '-1.25', '1,02', '', '9007199254740993'])
  })

  it('sorts only typed numbers by value and preserves textual codes and mixed columns', () => {
    const value = (v: string) => ({ v, num: true })
    const page = body(shown({ blocks: [{ t: 'table', head: ['금액', '비율', '코드', '메모'], rows: [
      [value('1,200'), value('15%'), '010', value('15%')],
      [value('950'), value('0.5'), '002', { v: '0.5', num: false }],
      ['', value('-3%'), '001', value('-3%')],
    ] }] }))
    const grid = within(page.getByRole('table'))
    const sorted = (header: string, index: number) => {
      const button = grid.getByRole('button', { name: header })
      const order = () => button.closest('th')?.getAttribute('aria-sort')
      for (let i = 0; i < 3 && order() !== 'ascending'; i++) fireEvent.click(button)
      return grid.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[index]?.textContent)
    }
    expect(sorted('금액', 0)).toEqual(['950', '1,200', ''])
    expect(sorted('비율', 1)).toEqual(['-3%', '15%', '0.5'])
    expect(sorted('코드', 2)).toEqual(['001', '002', '010'])
  })

  it('rerenders independent bar series with identical labels without leaving stale bars', () => {
    const errors = vi.spyOn(console, 'error')
    const bars = (labels: string[]) => {
      const series = labels.map((label, index) => ({ label, values: [index + 1] }))
      const message = shown({ blocks: [{ ...chart, series }] })
      return html`<${MessageBody} message=${message} author="atelier" compact=${false} />`
    }
    const page = render(bars(['완료', '완료']))
    const titles = () => Array.from(page.container.querySelectorAll('rect title'), node => node.textContent)
    expect(titles()).toEqual(['완료 (1분기): 1', '완료 (1분기): 2'])
    page.rerender(bars(['대기']))
    expect(titles()).toEqual(['대기 (1분기): 1'])
    expect(errors).not.toHaveBeenCalled()
  })

  it('keeps same-size uploads distinct from the receipts with matching metadata', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('fetch', vi.fn(async () => new Response(null, { status: 404 })))
    const file = { media_type: 'audio/wav', bytes: 123, name: 'memo.wav' }
    const feed = rows(item(1, 'a', { media: [{ ...file, id: 'att_' + 'f'.repeat(64) }], attachments: [file, file] }))
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    fireEvent.click(page.getByText('전송 기록의 첨부 파일 2개'))
    await waitFor(() => expect(page.getByTestId('attachment-audio-card').querySelector('[role="alert"]')).not.toBeNull())
    expect(page.container.querySelectorAll('.ct-record-files .ct-file')).toHaveLength(2)
  })

  it('releases audio, video and poster together when a new session reads the same receipt', async () => {
    authSession.value = makeSignedInSession()
    vi.stubGlobal('IntersectionObserver', undefined)
    const created: string[] = []
    const released: string[] = []
    vi.stubGlobal('URL', class extends URL {
      static createObjectURL() {
        const url = 'blob:playback-' + created.length
        created.push(url)
        return url
      }
      static revokeObjectURL(url: string) { released.push(url) }
    })
    const audio = 'att_' + 'a'.repeat(64)
    const video = 'att_' + 'b'.repeat(64)
    let permitted = true
    const fetchFile = vi.fn<typeof fetch>(async input => {
      if (!permitted) return new Response(null, { status: 403 })
      const url = new URL(String(input))
      const type = url.searchParams.has('max_px') ? 'image/png'
        : url.pathname.endsWith(audio) ? 'audio/mpeg' : 'video/mp4'
      return new Response(new Uint8Array([1, 2, 3]), { headers: { 'Content-Type': type } })
    })
    vi.stubGlobal('fetch', fetchFile)
    const receipt = () => shown({ media: [
      { id: audio, media_type: 'audio/mpeg', bytes: 3, name: 'call.mp3' },
      { id: video, media_type: 'video/mp4', bytes: 3, name: 'demo.mp4' },
    ] })
    const page = body(receipt())
    const refresh = () => page.rerender(html`<${MessageBody} message=${receipt()} author="atelier" compact=${false} />`)
    await waitFor(() => {
      expect(page.container.querySelector('audio[src]')).toBeTruthy()
      expect(page.container.querySelector('video[src][poster]')).toBeTruthy()
    })
    const previous = page.container.querySelector('video')
    const rate = page.getByTestId('video-rate-toggle')
    fireEvent.click(rate)
    refresh()
    expect(page.container.querySelector('video')).toBe(previous)
    expect(page.getByTestId('video-rate-toggle').textContent?.trim()).toBe('1.25x')
    expect(fetchFile).toHaveBeenCalledTimes(3)
    expect(released).toHaveLength(0)
    fetchFile.mockClear()
    permitted = false
    act(() => { bumpSessionEpoch(); refresh() })
    expect(page.container.querySelector('audio, video')).toBeNull()
    await waitFor(() => expect(page.getAllByRole('alert')).toHaveLength(2))
    // The replacement session must recheck the originals. A refused
    // video may not cause a separate request for its poster.
    const refused = fetchFile.mock.calls.map(([input, options]) => {
      const url = new URL(String(input))
      return { path: url.pathname + url.search, range: new Headers(options?.headers).get('Range') }
    })
    expect(refused).toHaveLength(2)
    expect(refused).toEqual(expect.arrayContaining([audio, video].map(id => ({
      path: `/api/v1/attachments/${id}`, range: 'bytes=0-0',
    }))))
    expect(created).toHaveLength(3)
    expect(released.slice().sort()).toEqual(created.slice().sort())
    expect(page.container.querySelector('audio, video')).toBeNull()
    permitted = true
    for (const button of page.getAllByRole('button', { name: '다시 불러오기' })) fireEvent.click(button)
    await waitFor(() => {
      expect(page.container.querySelector('audio[src]')).toBeTruthy()
      expect(page.container.querySelector('video[src][poster]')).toBeTruthy()
    })
    expect(page.getByTestId('video-rate-toggle').textContent?.trim()).toBe('1x')
    const newReads = fetchFile.mock.calls.slice(refused.length).map(([input]) => new URL(String(input)))
    expect(newReads.filter(url => url.searchParams.has('max_px')).map(url => url.pathname))
      .toEqual([`/api/v1/attachments/${video}`])
    expect(created).toHaveLength(6)
    expect(released).not.toContain(page.container.querySelector('audio')!.getAttribute('src'))
    page.unmount()
    expect(released.slice().sort()).toEqual(created.slice().sort())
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
    fireEvent.click(view.getByRole('button', { name: /이 스레드의 다른 메시지 1건/ }))
    expect(view.getByText('요약 3')).toBeTruthy()
  })

  it('flags an unreadable receipt in the thread without inventing a file or dropping the reply', () => {
    const feed = rows(item(1, 'a'), { ...item(2, 'a'), uploads_unreadable: true, raw: 'private.pdf' },
      { ...item(3, 'b'), message: undefined, service: 'discord', tenant_id: '123', uploads_unreadable: true,
        state: 'unconfirmed' })
    expect(feed.map(row => row.outcome)).toEqual(['succeeded', 'unsettled', 'unsettled'])
    expect(feed[1]?.search).toContain(normalizeActivity('첨부 기록'))
    expect(JSON.stringify(feed)).not.toContain('private.pdf')
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    expect(page.getByText('전송 미확인 · 첨부 기록을 읽지 못했습니다')).toBeTruthy()
    const toggle = page.getByRole('button', { name: /다른 메시지 1건.*첨부 확인 필요 1건/ })
    fireEvent.click(toggle)
    expect(page.getByText('요약 2')).toBeTruthy()
    expect(page.getByText('답변 확인 · 첨부 기록을 읽지 못했습니다')).toBeTruthy()
    expect(page.container.querySelector('.ct-uploads')).toBeNull()
  })

  it('keeps a partial file delivery attached to the answer, even inside a folded thread', () => {
    const first = { state: 'confirmed', count: 2, required: true, remote_ids: ['FILE1', 'FILE2'] }
    const missing = { state: 'not_sent', count: 1, required: false }
    const unknown = { state: 'unconfirmed', count: 10, required: true }
    const feed = rows(item(1, 'a'), { ...item(2, 'a'), state: 'unconfirmed', uploads: [first, unknown, missing] },
      { ...item(3, 'b'), uploads: [missing] })
    expect(feed.map(row => row.outcome)).toEqual(['succeeded', 'unsettled', 'failed'])
    expect(feed[1]?.search).toContain(normalizeActivity('FILE1'))
    expect(feed[2]?.receipt.state).toBe('confirmed')
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    expect(page.getByText('답변 확인 · 첨부 누락')).toBeTruthy()
    const toggle = page.getByRole('button', { name: /다른 메시지 1건.*첨부 확인 필요 1건/ })
    expect(page.queryByText('FILE1')).toBeNull()
    fireEvent.click(toggle)
    expect(page.getByText('전송 미확인 · 첨부 미확인·누락')).toBeTruthy()
    const counts = page.getByText('첨부 13개 중 2개 확인', { selector: 'summary' })
    expect(counts.textContent).toContain('미확인 10개')
    expect(counts.textContent).toContain('미발신 1개')
    fireEvent.click(counts)
    const groups = within(counts.parentElement!).getAllByRole('listitem')
    expect(groups).toHaveLength(3)
    expect(groups[0]?.textContent).toContain('파일 ID')
    expect(groups[0]?.textContent).toContain('FILE1')
    expect(groups[1]?.textContent).toContain('필수 파일 10개')
    expect(groups[2]?.textContent).toContain('보충 파일 1개')
    expect(groups[2]?.querySelector('code')).toBeNull()
  })

  it('shows confirmed Discord file batches without requiring a readable answer source', () => {
    const id = '18446744073709551615'
    const feed = rows({ ...item(1, 'c'), message: undefined, service: 'discord', tenant_id: '123',
      uploads: [{ state: 'confirmed', required: false, count: 9, remote_ids: [id] }] })
    expect(feed[0]?.outcome).toBe('succeeded')
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    fireEvent.click(page.getByText('첨부 9개 중 9개 확인'))
    expect(page.getByText('메시지 ID')).toBeTruthy()
    expect(page.getByText(id).closest('a')).toBeNull()
  })

  it('exposes hidden send problems in collapsed previews and reads expanded threads chronologically', () => {
    const feed = rows(
      { ...item(1, 'a', { writer: 'sender' }), kind: 'message', state: 'received' },
      { ...item(2, 'a'), state: 'unconfirmed' }, { ...item(3, 'a'), state: 'not_sent' },
    )
    const page = render(html`<${ConnectorTimeline} sources=${[]} rows=${feed} sourcesReady renderResult=${() => null} />`)
    const messages = () => page.getAllByText(/^요약 \d$/).map(node => node.textContent)
    expect(messages()).toEqual(['요약 1'])
    fireEvent.click(page.getByRole('button', { name: /다른 메시지 2건.*전송 미확인 1건.*발신 안 됨 1건/ }))
    expect(messages()).toEqual(['요약 3', '요약 2', '요약 1'])
    fireEvent.click(page.getByRole('button', { name: '스레드 접기' }))
    fireEvent.click(page.getByRole('button', { name: '최신순' }))
    expect(messages()).toEqual(['요약 3'])
    fireEvent.click(page.getByRole('button', { name: '이 스레드의 다른 메시지 2건 전송 미확인 1건' }))
    expect(messages()).toEqual(['요약 3', '요약 2', '요약 1'])
  })

  it('keeps a channel in order across other conversations and does not group missing records', () => {
    const channel = { context: { id: 'a'.repeat(64), kind: 'conversation' } }
    const feed = rows(item(1, 'a', channel), item(2, 'a', channel), item(3, 'a', { status: 'withheld' }), item(4, 'a', channel))
    const grouped = streamItems(feed)
    expect(grouped.map(x => x.kind)).toEqual(['chat', 'row', 'row'])
    expect(grouped[0]?.kind === 'chat' && grouped[0].rows.length).toBe(2)
  })
})
