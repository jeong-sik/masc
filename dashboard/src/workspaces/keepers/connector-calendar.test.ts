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
    expect(view.getByText('내 응답 · 참석')).toBeTruthy()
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
