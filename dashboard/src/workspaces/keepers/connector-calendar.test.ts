// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { connectorResult } from './connector-results'
import { ConnectorOutput } from './connector-result-cards'

const main = { id: 'booking-1', summary: 'Rehearsal', start: '2026-01-02T08:30:00+09:00', end: '2026-01-02T09:30:00+09:00' }
const show = (tool: string, raw: unknown) => {
  const result = connectorResult(tool, JSON.stringify({ structuredContent: raw }))
  if (!result) throw new Error('No event view')
  return render(html`<${ConnectorOutput} result=${result}>Original<//>`)
}
describe('Reading recorded appointments', () => {
  afterEach(() => { cleanup(); vi.unstubAllGlobals() })
  it('shows the final included day even across month boundaries and preserves exclusive endpoints in the table', () => {
    const view = show('google_calendar_search_events', {
      events: [
        { ...main, start_date: '2028-02-28', end_date: '2028-03-01', my_response_status: 'accepted' },
        { ...main, id: 'b', start_date: '2028-03-01', end_date: '2028-03-02', summary: 'Opening' },
      ], next_page_token: 'not-displayed',
    })
    expect(view.getByText('종일 · 2028-02-28 – 2028-02-29')).toBeTruthy()
    expect(view.getByText('종일')).toBeTruthy()
    expect(view.getByText('캘린더 응답 · 참석')).toBeTruthy()
    expect(view.getByText('다음 페이지가 있습니다.')).toBeTruthy()
    expect(view.queryByText('not-displayed')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(within(view.getByRole('table')).getByText('2028-03-02')).toBeTruthy()
  })

  it('handles a returned invitation, response status, verified meeting and documents without any lookup', () => {
    vi.stubGlobal('fetch', vi.fn())
    const view = show('googlecalendar_read_event', {
      ...main, display_url: 'https://calendar.google.com/calendar/event?eid=a', hangout_link: 'https://meet.google.com/abc-defg-hij',
      organizer: { display_name: 'Han' }, location: 'Hall A', description: '<strong>Bring notes</strong><img src="https://example.org/image">',
      attendees: [{ display_name: 'Jo', response_status: 'accepted' }, { display_name: 'Yun', response_status: 'tentative', optional: true }],
      attendees_omitted: true, recurring_event_id: 'alternate',
      attachments: [{ title: 'Score', file_url: 'https://docs.google.com/document/d/example' },
        { title: 'Photo', file_url: 'https://example.org/file' }],
    })
    expect(view.getByRole('link', { name: 'Rehearsal' })).toBeTruthy()
    expect(view.getByRole('link', { name: 'Google Meet 참여' })).toBeTruthy()
    expect(view.getByRole('link', { name: 'Score' })).toBeTruthy()
    expect(view.queryByRole('link', { name: 'Photo' })).toBeNull()
    for (const text of ['참석 1', '미정 1', '일부 참석자만 표시', '반복', 'Han']) expect(view.getByText(text)).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Rehearsal 일정 상세' }))
    expect(view.getByText('Bring notes').tagName).toBe('STRONG')
    expect(view.container.querySelector('img')).toBeNull()
    expect(view.getByText('Yun').closest('li')?.textContent).toContain('선택')
    expect(fetch).not.toHaveBeenCalled()
  })

  it('shows a plain description whole, with its line breaks and a lone less-than sign', () => {
    const view = show('googlecalendar_read_event', { ...main, description: 'ETA < 5 min\nBring notes' })
    fireEvent.click(view.getByRole('button', { name: 'Rehearsal 일정 상세' }))
    const note = view.getByText(/ETA < 5 min/)
    expect(note.tagName).toBe('P')
    expect(note.textContent).toBe('ETA < 5 min\nBring notes')
    expect(view.queryByText('본문은 결과 원문에서 확인하세요.')).toBeNull()
  })

  it('keeps an angle-bracketed meeting URL inside a plain invitation', () => {
    const description = 'Join the rehearsal\n<https://example.org/meet>\nBring notes'
    const view = show('googlecalendar_read_event', { ...main, description })
    fireEvent.click(view.getByRole('button', { name: 'Rehearsal 일정 상세' }))
    expect(view.getByText(/https:\/\/example\.org\/meet/).textContent).toBe(description)
  })

  it('avoids a meeting action on a cancelled event and never promotes placeholder end times', () => {
    const view = show('googlecalendar_get_event', {
      ...main, start: { dateTime: '2026-04-02T09:30:00', timeZone: 'Asia/Seoul' },
      end: { dateTime: '2026-04-02T09:45:00' }, endTimeUnspecified: true, status: 'cancelled',
      conferenceData: { entryPoints: [{ entryPointType: 'video', uri: 'https://meet.google.com/abc-defg-hij' }] },
    })
    expect(view.getByText('09:30 · 종료 미정')).toBeTruthy()
    expect(view.queryByText(/09:45/)).toBeNull()
    expect(view.getByText('취소')).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
  })

  it.each([
    { start: { date: '2026-02-29' }, end: undefined },
    { start: { date: '2026-01-02', dateTime: main.start } },
    { start: { date: '2026-01-02' }, end: { date: '2026-01-01' } },
    { start: { dateTime: main.start }, end: { date: '2026-01-03' } },
    { start: { dateTime: '2026-04-02T14:00:00', timeZone: 'No/SuchZone' } },
    { start: '2026-04-01T19:00:00' },
  ])('keeps invalid and conflicting time data in the original for %j', fields => {
    expect(connectorResult('googlecalendar_get_event', JSON.stringify({ ...main, ...fields }))).toBeNull()
  })
})

describe('Calendar batches and shared calendar copies', () => {
  afterEach(cleanup)
  const failed = { error: 'not_found', detail: 'private failure details' }
  const link = 'https://calendar.google.com/calendar/event?eid=abc'
  const meet = 'https://meet.google.com/abc-defg-hij'

  it.each(['google_calendar_batch_read_event', 'googlecalendar_batch_read_event'])(
    'preserves the returned events in order and counts only per-event errors for %s', tool => {
      const responses = [failed, main, { error: 'gone' }, { ...main, id: 'second', summary: 'Doors open', description: '<b>Bring ID</b>' }]
      const result = connectorResult(tool, JSON.stringify({ structuredContent: { responses } }))
      expect(result).toMatchObject({
        kind: 'list', page: { more: false, incomplete: true, unreadCount: 2 },
        items: [{ title: 'Rehearsal' }, { title: 'Doors open' }],
      })
      const view = show(tool, { responses })
      expect(view.getAllByRole('button', { name: /일정 상세/ })).toHaveLength(2)
      expect(view.getByText('일정 2건을 읽지 못했습니다.')).toBeTruthy()
      expect(view.queryByText(/private failure details|not_found|gone/)).toBeNull()
      fireEvent.click(view.getByRole('radio', { name: '표' }))
      const table = within(view.getByRole('table'))
      expect(table.getByText('Rehearsal')).toBeTruthy()
      expect(table.getByText('Doors open')).toBeTruthy()
      expect(table.queryByText(/<b>/)).toBeNull()
    })

  it('keeps all failures, envelope errors and malformed responses in the original record', () => {
    for (const raw of [
      { responses: [failed] }, { responses: [main], error: 'batch failed' },
      { responses: [main, { error: 'missing', detail: 7 }] }, { responses: [main, { error: {} }] },
      { responses: [main, { ...main, error: 'failed' }] }, { responses: [main, { isError: true }] },
      { responses: [main, { id: 'unreadable' }] },
    ]) {
      expect(connectorResult('google_calendar_batch_read_event', JSON.stringify(raw))).toBeNull()
    }
    const result = connectorResult('google_calendar_batch_read_event', JSON.stringify({ responses: [main] }))
    expect(result?.kind === 'list' && result.page).toBeUndefined()
  })

  it.each([
    { is_self: true, response_status: 'accepted' },
    { self: true, responseStatus: 'accepted' },
  ])('reports the copy response once for %j without claiming the user is attending', attendee => {
    const attendees = [{ email: 'shared@example.org', ...attendee }, { display_name: 'Han', response_status: 'declined' }]
    const view = show('google_calendar_read_event', { ...main, attendees })
    expect(view.getByText('캘린더 응답 · 참석')).toBeTruthy()
    expect(view.queryByText(/내 응답/)).toBeNull()
    expect(view.getByText('참석 1')).toBeTruthy()
    expect(view.getByText('불참 1')).toBeTruthy()
    view.unmount()
    const search = show('google_calendar_search_events', { events: [{ ...main, attendees, my_response_status: 'accepted' }] })
    expect(search.getAllByText('캘린더 응답 · 참석')).toHaveLength(1)
  })

  it('does not infer a response from an organizer, unrelated guest or conflicting replies', () => {
    const self = { display_name: 'Studio', is_self: true, response_status: 'accepted' }
    for (const fields of [
      { organizer: self, attendees: [{ ...self, is_self: false }] },
      { attendees: [self], my_response_status: 'declined' },
      { attendees: [self, { ...self, response_status: 'declined' }] },
    ]) {
      const view = show('google_calendar_fetch', { ...main, ...fields })
      expect(view.queryByText(/캘린더 응답|내 응답/)).toBeNull()
      view.unmount()
    }
  })

  it('compares offsetless times only within their reported zone and rejects reversed intervals', () => {
    const start = { dateTime: '2026-01-02T10:00:00', timeZone: 'Asia/Seoul' }
    const end = { dateTime: '2026-01-02T09:00:00', timeZone: 'Asia/Seoul' }
    expect(connectorResult('googlecalendar_get_event', JSON.stringify({ ...main, start, end }))).toBeNull()
    const valid = show('googlecalendar_get_event', { ...main, start, end: { dateTime: '2026-01-03T09:00' } })
    expect(valid.getByText('10:00 – 2026-01-03 09:00')).toBeTruthy()
    expect(valid.getByText('Asia/Seoul')).toBeTruthy()
  })

  it('accepts the recorded web_link for fetch and search with blank display URLs', () => {
    const event = { ...main, display_url: '', web_link: link }
    for (const [tool, raw] of [['google_calendar_fetch', event], ['google_calendar_search', { events: [event] }]] as const) {
      const view = show(tool, raw)
      expect(view.getByRole('link', { name: 'Rehearsal' }).getAttribute('href')).toBe(link)
      view.unmount()
    }
  })

  it('keeps details readable without promoting conflicting calendar or meeting links', () => {
    const video = (uri: string) => ({ entryPoints: [{ entryPointType: 'video', uri }] })
    for (const fields of [
      { display_url: link, web_link: link + '2' },
      { web_link: 'https://www.google.com/url?q=example.org' },
      { hangout_link: 'https://meet.google.com.example.org/abc-defg-hij' },
      { hangout_link: 'https:////meet.google.com/abc-defg-hij' },
      { hangout_link: 'https://meet.google.com/new' },
      { hangout_link: 'https://meet.google.com/landing' },
      { display_url: 'https://www.google.com/search?q=test' },
      { hangout_link: meet, conferenceData: video('https://meet.google.com/xyz-defg-hij') },
    ]) {
      const view = show('google_calendar_fetch', { ...main, ...fields })
      expect(view.getByText('Rehearsal')).toBeTruthy()
      expect(view.queryByRole('link')).toBeNull()
      view.unmount()
    }
    const matching = show('googlecalendar_get_event', { ...main, hangoutLink: meet, conferenceData: video(meet + '?authuser=1') })
    expect(matching.getByRole('link', { name: 'Google Meet 참여' }).getAttribute('href')).toBe(meet)
  })
  it('identifies a meeting entirely within one copy of a repeated local hour', () => {
    const cutoff = Date.parse('2026-11-01T06:00:00Z')
    const offset = vi.spyOn(Date.prototype, 'getTimezoneOffset').mockImplementation(function (this: Date) {
      return this.valueOf() < cutoff ? 240 : 300
    })
    try {
      const view = show('google_calendar_search_events', { events: ['-04:00', '-05:00'].map((zone, i) => ({
        ...main, id: String(i), start: '2026-11-01T01:15:00' + zone, end: '2026-11-01T01:45:00' + zone,
      })) })
      const times = [...view.container.querySelectorAll('.cg-time')].map(row => row.textContent)
      expect(times).toHaveLength(2)
      for (const time of times) expect(time).toContain('GMT')
      expect(times[0]).not.toBe(times[1])
    } finally { offset.mockRestore() }
  })

  it('keeps a malformed end distinct from an omitted or placeholder end', () => {
    const read = (end: unknown, unset = false) => connectorResult('googlecalendar_get_event',
      JSON.stringify({ ...main, start: { date: '2026-07-14' }, end, endTimeUnspecified: unset }))
    expect(read({ date: 27 })).toBeNull()
    expect(read(undefined)).toBeTruthy()
    expect(read({ date: 27 }, true)).toBeTruthy()
  })

  it('does not treat an empty truncated page as a complete calendar', () => {
    const view = show('google_calendar_search_events', { events: [], truncated: true })
    expect(view.queryByText('검색 결과가 없습니다.')).toBeNull()
    expect(view.getByText('검색이 완료되지 않았습니다.')).toBeTruthy()
  })

  it('counts an anonymous reply and marks any discarded guests as missing', () => {
    const view = show('google_calendar_read_event', {
      ...main, attendees: [{ displayName: 'Kim', responseStatus: 'accepted' }, { responseStatus: 'declined' }, null],
    })
    expect(view.getByText('참석 1')).toBeTruthy()
    expect(view.getByText('불참 1')).toBeTruthy()
    expect(view.getByText('일부 참석자만 표시')).toBeTruthy()
  })
})
