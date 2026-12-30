// @vitest-environment jsdom

import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { nowSecondsSignal } from '../../lib/now-signal'
import { ScheduleActionDialog, type ScheduleDialog } from './schedule-editor'
import type { ScheduleRow } from './schedule-observation'

const stored: ScheduleRow = {
  scheduleId: 'sched-dashboard-fixture',
  scheduleInstanceId: '01a0d0e7-dd7a-7000-a714-b85ba455ddcd',
  status: 'scheduled',
  dueAt: '1970-01-01T00:04:20.000Z',
  nextDueAt: '1970-01-01T00:04:20.000Z',
  requestedAt: '1970-01-01T00:01:40.000Z',
  requestedBy: 'requester',
  requestedByKind: 'human_operator',
  createdAt: '1970-01-01T00:01:41.000Z',
  editedAt: null,
  expiresAt: null,
  expiresAtUnix: null,
  cancellation: null,
  recurrence: 'every 60s',
  repeat: { kind: 'interval', seconds: 60 },
  definition: null,
  keeperName: null,
  target: null,
  summary: null,
  message: null,
  action: undefined,
  lastWake: {
    attemptId: '01a0d0e7-dd7a-7001-a714-b85ba455ddcd',
    status: 'succeeded',
    settlement: 'accepted',
    dueAt: '1970-01-01T00:03:20.000Z',
    dispatchStartedAt: '1970-01-01T00:03:22.000Z',
    dispatchFinishedAt: '1970-01-01T00:03:23.000Z',
    receipt: null,
    reaction: null,
    error: null,
  },
  queueStatus: null,
  hold: null,
}
const wake: NonNullable<ScheduleRow['definition']> & { readonly kind: 'keeper' } = {
  kind: 'keeper', keeper: 'reporter', message: '확인', title: null, urgency: null, delivery: null, watch: null,
}
const editing = (change: Partial<ScheduleRow>): ScheduleDialog => ({ kind: 'edit', row: { ...stored, definition: wake, ...change } })

function editor(dialog: ScheduleDialog = { kind: 'create' }) {
  const send = vi.fn(async (_body: Record<string, unknown>) => {})
  const close = vi.fn()
  const show = (busy = false, error: string | null = null) => html`
    <${ScheduleActionDialog} dialog=${dialog} defaultKeeper="reporter" keepers=${['reporter']}
      busy=${busy} error=${error} onSubmit=${send} onClose=${close} />
  `
  const view = render(show())
  const form = view.container.querySelector('form')!
  const field = (name: string) => form.elements.namedItem(name) as HTMLInputElement
  const prompt = field('message')
  const submit = form.querySelector('button[type="submit"]')!
  const repeat = (name: string) => fireEvent.click(view.getByRole('radio', { name }))
  const button = (name: string) => view.getByRole('button', { name })
  const sent = () => send.mock.lastCall![0]
  return { view, form, show, field, prompt, send, close, submit, repeat, button, sent }
}

/** Lays the drawn day out 1,440 pixels wide, so a pixel is a minute, and the week 700 wide. */
function layOut() {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
    return new DOMRect(0, 0, this.className === 'wk-when-week' ? 700 : 1440, 40)
  })
}

const NOW = new Date(2026, 11, 24, 21, 17, 40)
const iso = (day: number, hour: number, minute: number, second = 0) => new Date(2026, 11, day, hour, minute, second).toISOString()

beforeEach(() => {
  vi.useFakeTimers({ now: NOW, toFake: ['Date'] })
  nowSecondsSignal.value = NOW.getTime() / 1000
  // jsdom has no pointer capture.
  HTMLElement.prototype.setPointerCapture = vi.fn()
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.useRealTimers()
})

describe('ScheduleActionDialog', () => {
  it('keeps the submitted draft and Tab inside the dialog until a rejected write can be retried', () => {
    const { form, show, view, prompt, send, close, submit } = editor()
    fireEvent.change(prompt, { target: { value: '아침 브리핑' } })
    prompt.focus()
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledWith(expect.objectContaining({ message: '아침 브리핑', keeper_name: 'reporter' }))
    view.rerender(show(true))
    expect(document.activeElement).toBe(submit)
    expect(submit.matches(':disabled')).toBe(false)
    expect(submit.getAttribute('aria-disabled')).toBe('true')
    expect(prompt.matches(':disabled')).toBe(true)
    expect(fireEvent.keyDown(submit, { key: 'Tab' })).toBe(false)
    expect(fireEvent.keyDown(submit, { key: 'Tab', shiftKey: true })).toBe(false)
    fireEvent.click(submit)
    fireEvent.keyDown(submit, { key: 'Escape' })
    expect(close).not.toHaveBeenCalled()
    expect(send).toHaveBeenCalledTimes(1)
    view.rerender(show(false, '예약 정보를 확인하세요.'))
    expect(document.activeElement).toBe(view.getByRole('alert'))
    expect(prompt.value).toBe('아침 브리핑')
    expect(prompt.matches(':disabled')).toBe(false)
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledTimes(2)
  })

  it('links a whitespace error to the offending field and removes the message on correction', () => {
    const { form, view, prompt, send, field } = editor()
    fireEvent.change(prompt, { target: { value: '   ' } })
    fireEvent.submit(form)
    const problem = view.getByRole('alert')
    expect(document.activeElement).toBe(prompt)
    expect(prompt.getAttribute('aria-invalid')).toBe('true')
    expect(prompt.getAttribute('aria-describedby')).toBe(problem.id)
    expect(prompt.closest('.wk-field')?.contains(problem)).toBe(true)
    expect(field('keeper').hasAttribute('aria-invalid')).toBe(false)
    expect(send).not.toHaveBeenCalled()
    fireEvent.input(prompt, { target: { value: '검토해 주세요' } })
    expect(view.queryByRole('alert')).toBeNull()
    expect(prompt.hasAttribute('aria-invalid')).toBe(false)
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledTimes(1)
  })

  it('moves the time by pressing and dragging the drawn day, and with the keys', () => {
    layOut()
    const { view, form, prompt, repeat, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('요일마다')
    const handle = () => view.getByRole('slider', { name: '실행 시각' })
    const line = handle().closest('.wk-ruler')!
    fireEvent.pointerDown(line, { button: 0, clientX: 487 })
    expect(handle().getAttribute('aria-valuetext')).toBe('08:05')
    fireEvent.pointerMove(line, { clientX: 553 })
    fireEvent.pointerUp(line)
    fireEvent.pointerMove(line, { clientX: 900 })
    expect(handle().getAttribute('aria-valuetext')).toBe('09:15')
    const times = [
      { key: 'ArrowRight' }, { key: 'ArrowLeft', shiftKey: true }, { key: 'ArrowRight' }, { key: 'ArrowLeft', shiftKey: true }, { key: 'PageUp' },
    ].map((press) => {
      fireEvent.keyDown(handle(), press)
      return handle().getAttribute('aria-valuetext')
    })
    expect(times).toEqual(['09:20', '09:19', '09:20', '09:19', '10:19'])
    fireEvent.submit(form)
    expect(sent()).toEqual({
      schedule_id: expect.any(String), keeper_name: 'reporter', message: '확인', recurrence_kind: 'cron', recurrence_cron: '19 10 * * 1-5',
      recurrence_timezone: expect.any(String),
    })
  })

  it('takes hold of a handle without moving a time that is off the five-minute steps', () => {
    layOut()
    const { view, prompt, form, repeat, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('요일마다')
    fireEvent.change(view.getByLabelText('실행 시각', { selector: 'input' }), { target: { value: '09:13' } })
    const handle = view.getByRole('slider', { name: '실행 시각' })
    fireEvent.pointerDown(handle, { button: 0, clientX: 553 })
    fireEvent.pointerMove(handle, { clientX: 555 })
    fireEvent.pointerUp(handle)
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_cron: '13 9 * * 1-5' })
  })

  it('turns days on by sweeping over them, and one at a time by the keyboard', () => {
    layOut()
    const { view, prompt, form, repeat, button, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('요일마다')
    const week = view.getByRole('group', { name: '요일' })
    // Monday to Friday are on. From Monday to Wednesday turns them off, and back on Tuesday leaves Wednesday as it was.
    fireEvent.pointerDown(button('월요일'), { button: 0, clientX: 50 })
    fireEvent.pointerMove(week, { clientX: 250, buttons: 1 })
    fireEvent.pointerMove(week, { clientX: 150, buttons: 1 })
    fireEvent.pointerUp(week)
    // The browser ends the press with a click of its own.
    fireEvent.click(button('화요일'), { detail: 1 })
    // Passing over the row afterwards sets nothing.
    fireEvent.pointerMove(week, { clientX: 350 })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_cron: '0 9 * * 3,4,5' })
    fireEvent.click(button('일요일'))
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_cron: '0 9 * * 3,4,5,0' })
    fireEvent.click(button('매일'))
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_kind: 'daily', recurrence_hour: 9, recurrence_minute: 0 })
  })

  it('names what is missing on the control that can put it right', () => {
    const { view, prompt, form, repeat, button, send, field } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('cron')
    fireEvent.change(field('when'), { target: { value: '  ' } })
    fireEvent.submit(form)
    expect(document.activeElement).toBe(field('when'))
    expect(field('when').getAttribute('aria-describedby')).toBe(view.getByRole('alert').id)
    repeat('요일마다')
    expect(view.queryByRole('alert')).toBeNull()
    for (const day of ['월', '화', '수', '목', '금']) fireEvent.click(button(`${day}요일`))
    fireEvent.submit(form)
    expect(document.activeElement).toBe(button('월요일'))
    expect(send).not.toHaveBeenCalled()
  })

  it('keeps what was set for each way of repeating and sends only the chosen one', () => {
    const { view, prompt, form, repeat, field, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('요일마다')
    fireEvent.change(field('when'), { target: { value: '' } })
    fireEvent.change(view.getByLabelText('실행 시각', { selector: 'input' }), { target: { value: '13:13' } })
    repeat('간격마다')
    fireEvent.change(view.getByRole('spinbutton', { name: '반복 간격' }), { target: { value: '4' } })
    fireEvent.change(view.getByRole('combobox', { name: '반복 간격 단위' }), { target: { value: '60' } })
    fireEvent.submit(form)
    expect(sent()).toEqual({
      schedule_id: expect.any(String), keeper_name: 'reporter', message: '확인', recurrence_kind: 'interval', recurrence_interval_sec: 240,
      due_at_iso: new Date(2026, 11, 24, 21, 20).toISOString(),
    })
    fireEvent.keyDown(view.getByRole('slider', { name: '반복 간격' }), { key: 'ArrowRight' })
    const amount = view.getByRole('spinbutton', { name: '반복 간격' }) as HTMLInputElement
    expect(amount.value).toBe('5')
    fireEvent.change(amount, { target: { value: '10' } })
    fireEvent.keyDown(view.getByRole('slider', { name: '반복 간격' }), { key: 'ArrowRight', shiftKey: true })
    expect(amount.value).toBe('15')
    repeat('요일마다')
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_cron: '13 13 * * 1-5' })
  })

  it('picks a day on the strip and never a time that has passed', () => {
    layOut()
    const { view, prompt, form, button, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    fireEvent.click(button('12월 26일 토요일'))
    fireEvent.pointerDown(view.getByRole('slider', { name: '실행 시각' }).closest('.wk-ruler')!, { button: 0, clientX: 480 })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_kind: 'one_shot', due_at_iso: new Date(2026, 11, 26, 8, 0).toISOString() })
    // Eight in the morning is over today, so today starts at its next free step.
    fireEvent.click(button('오늘, 12월 24일 목요일'))
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ due_at_iso: new Date(2026, 11, 24, 21, 20).toISOString() })
    fireEvent.click(button('1시간 뒤'))
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ due_at_iso: new Date(2026, 11, 24, 22, 17).toISOString() })
  })

  it('leaves the time of an edited schedule alone until it is changed', () => {
    const { view, prompt, form, sent } = editor(editing({
      repeat: { kind: 'cron', expression: '0 8,18 * * *', zone: 'UTC' }, nextDueAt: null, dueAt: null,
      expiresAt: '2027-01-15T08:00:00.000Z', expiresAtUnix: 1_800_000_000,
    }))
    fireEvent.change(prompt, { target: { value: '후' } })
    fireEvent.submit(form)
    expect(sent()).toEqual({ keeper_name: 'reporter', message: '후' })
    fireEvent.click(view.getByRole('button', { name: '18:00 빼기' }))
    fireEvent.submit(form)
    expect(sent()).toEqual({
      keeper_name: 'reporter', message: '후', recurrence_kind: 'daily', recurrence_hour: 8, recurrence_minute: 0,
      recurrence_second: 0, recurrence_timezone: 'UTC', expires_at_unix: 1_800_000_000,
    })
  })

  it('takes back what a press set when the browser turns the press into a scroll', () => {
    layOut()
    const { view, form, sent } = editor(editing({ repeat: { kind: 'one_shot' }, nextDueAt: iso(26, 9, 13) }))
    const line = view.getByRole('slider', { name: '실행 시각' }).closest('.wk-ruler')!
    fireEvent.pointerDown(line, { button: 0, clientX: 1000 })
    expect(view.getByLabelText('실행 시각', { selector: 'input' })).toHaveProperty('value', '16:40')
    fireEvent.pointerCancel(line)
    expect(view.getByLabelText('실행 시각', { selector: 'input' })).toHaveProperty('value', '09:13')
    fireEvent.submit(form)
    expect(sent()).toEqual({ keeper_name: 'reporter', message: '확인' })
  })

  it('keeps a time where it was let go, beside or on another one, and stays with the times when one goes', () => {
    layOut()
    const { view, form, repeat, button, prompt, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('요일마다')
    fireEvent.click(button('+ 시각'))
    const clock = (n: number) => view.getByLabelText(`실행 시각 ${n}`, { selector: 'input' }) as HTMLInputElement
    const handle = view.getByRole('slider', { name: '실행 시각 1' })
    fireEvent.pointerDown(handle, { button: 0, clientX: 540 })
    fireEvent.pointerMove(handle, { clientX: 1350 })
    fireEvent.pointerUp(handle)
    fireEvent.blur(handle)
    expect([clock(1).value, clock(2).value]).toEqual(['22:30', '21:30'])
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_cron: '30 21,22 * * 1-5' })
    fireEvent.click(button('21:30 빼기'))
    expect(document.activeElement).toBe(view.getByLabelText('실행 시각', { selector: 'input' }))
    for (let i = 1; i < 6; i++) fireEvent.click(button('+ 시각'))
    expect(button('+ 시각').getAttribute('aria-disabled')).toBe('true')
    fireEvent.click(button('+ 시각'))
    expect(view.getAllByRole('slider')).toHaveLength(6)
  })

  it('shows an interval as it is typed, in the unit it is typed in, and saves none that is not one', () => {
    const { view, form, repeat, prompt, field, send, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('간격마다')
    const amount = view.getByRole('spinbutton', { name: '반복 간격' }) as HTMLInputElement
    const unit = view.getByRole('combobox', { name: '반복 간격 단위' }) as HTMLSelectElement
    fireEvent.change(unit, { target: { value: '60' } })
    fireEvent.change(amount, { target: { value: '120' } })
    expect([amount.value, unit.value]).toEqual(['120', '60'])
    fireEvent.change(amount, { target: { value: '' } })
    fireEvent.blur(amount)
    expect(amount.value).toBe('')
    fireEvent.submit(form)
    expect(document.activeElement).toBe(field('when'))
    expect(view.getByRole('alert').textContent).toBe('반복 간격을 적으세요.')
    expect(send).not.toHaveBeenCalled()
    fireEvent.change(amount, { target: { value: '1.5' } })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_interval_sec: 90 })
    // Left alone, it is read in the unit it is whole in.
    expect([amount.value, unit.value]).toEqual(['90', '1'])
    // An arrow key past the last stop of the slider does not bring a longer interval back to it.
    fireEvent.change(amount, { target: { value: String(30 * 86_400) } })
    fireEvent.keyDown(view.getByRole('slider', { name: '반복 간격' }), { key: 'ArrowRight' })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_interval_sec: 30 * 86_400 })
  })

  it('moves the first run of a repeat on the day it was set for, to the second it had', () => {
    const { view, form, sent } = editor(editing({ repeat: { kind: 'interval', seconds: 600 }, nextDueAt: iso(30, 9, 0, 15) }))
    fireEvent.change(view.getByLabelText('첫 실행 시각', { selector: 'input' }), { target: { value: '08:30:15' } })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_interval_sec: 600, due_at_iso: iso(30, 8, 30, 15) })
    // A year passes through 0002, 0020 and 0202 while it is typed.
    const day = view.getByLabelText('첫 실행 날짜')
    for (const typed of ['0202-12-31', '20261-12-31']) {
      fireEvent.change(day, { target: { value: typed } })
      expect(day).toHaveProperty('value', typed)
    }
    fireEvent.change(day, { target: { value: '2026-12-31' } })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ due_at_iso: iso(31, 8, 30, 15) })
  })

  it('keeps the server instant when a zone cannot be previewed and drops it from a changed rule', () => {
    const due = '2027-02-01T03:12:00.000Z'
    const { view, form, sent, send } = editor(editing({
      repeat: { kind: 'daily', hour: 9, minute: 0, second: 0, zone: 'Pacific/Unknown' }, nextDueAt: due,
    }))
    const saved = () => form.querySelector<HTMLTimeElement>('[data-source="server"] time')
    const preview = () => form.querySelector<HTMLTimeElement>('[data-source="browser"] time')
    expect(saved()?.dateTime).toBe(due)
    expect(preview()).toBeNull()
    expect(form.querySelector('.wk-when-next[role="status"]')).not.toBeNull()
    fireEvent.submit(form)
    expect(sent()).not.toHaveProperty('recurrence_timezone')
    fireEvent.change(view.getByLabelText('실행 시각', { selector: 'input' }), { target: { value: '10:00' } })
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledTimes(1)
    fireEvent.change(view.getByRole('combobox', { name: '시간대' }), { target: { value: 'UTC' } })
    expect(preview()).toBeNull()
    expect(saved()).toBeNull()
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledTimes(1)
    const start = () => view.getByLabelText('시작 날짜', { selector: 'input' })
    expect(start()).toHaveProperty('value', '')
    fireEvent.change(start(), { target: { value: '2027-02-01' } })
    expect(preview()?.dateTime).toBe('2027-02-01T10:00:00.000Z')
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledTimes(2)
    expect(sent()).toMatchObject({ recurrence_timezone: 'UTC', recurrence_start_date: '2027-02-01', recurrence_hour: 10 })
    fireEvent.change(view.getByRole('combobox', { name: '시간대' }), { target: { value: 'Pacific/Unknown' } })
    expect(start()).toHaveProperty('value', '2027-02-01')
    fireEvent.change(start(), { target: { value: '2027-02-02' } })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_timezone: 'Pacific/Unknown', recurrence_start_date: '2027-02-02' })
  })

  it('accepts an explicitly named region outside the browser list and leaves resolution to the server', () => {
    const { view, form, prompt, repeat, send, sent } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    repeat('요일마다')
    fireEvent.change(view.getByRole('combobox', { name: '시간대' }), { target: { value: '' } })
    fireEvent.submit(form)
    expect(send).not.toHaveBeenCalled()
    fireEvent.input(view.getByLabelText('지역 이름'), { target: { value: 'Pacific/OnlyOnServer' } })
    expect(form.querySelector('[data-source="browser"]')).toBeNull()
    const start = view.getByLabelText('시작 날짜', { selector: 'input' })
    fireEvent.change(start, { target: { value: '2027-03-22' } })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({
      recurrence_kind: 'cron', recurrence_timezone: 'Pacific/OnlyOnServer', recurrence_start_date: '2027-03-22',
    })
    fireEvent.change(start, { target: { value: '' } })
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledTimes(2)
    expect(sent()).not.toHaveProperty('recurrence_start_date')
  })

  it('previews each day on the chosen clock and sends the start date for the server to resolve', () => {
    const { view, form, button, sent } = editor(editing({
      repeat: { kind: 'daily', hour: 9, minute: 0, second: 17, zone: 'UTC' }, nextDueAt: null, dueAt: null,
    }))
    const instants = () => Array.from(form.querySelectorAll('time'), (time) => time.dateTime)
    const zone = view.getByRole('combobox', { name: '시간대' })
    fireEvent.click(button('시작 날짜'))
    fireEvent.change(view.getByLabelText('시작 날짜', { selector: 'input' }), { target: { value: '2027-03-13' } })
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_timezone: 'UTC', recurrence_start_date: '2027-03-13' })
    expect(sent()).not.toHaveProperty('due_at_iso')
    expect(instants()[0]).toBe('2027-03-13T09:00:17.000Z')
    fireEvent.change(zone, { target: { value: '-05:00' } })
    expect(instants().slice(0, 2)).toEqual(['2027-03-13T14:00:17.000Z', '2027-03-14T14:00:17.000Z'])
    fireEvent.change(zone, { target: { value: 'America/New_York' } })
    expect(instants().slice(0, 2)).toEqual(['2027-03-13T14:00:17.000Z', '2027-03-14T13:00:17.000Z'])
    fireEvent.submit(form)
    expect(sent()).toMatchObject({ recurrence_timezone: 'America/New_York', recurrence_start_date: '2027-03-13', recurrence_second: 17 })
    expect(sent()).not.toHaveProperty('due_at_iso')
    fireEvent.click(button('시작 날짜'))
    fireEvent.submit(form)
    expect(sent()).not.toHaveProperty('recurrence_start_date')
    expect(sent()).not.toHaveProperty('due_at_iso')
  })

  it('offers no repeat for a wake that waits for a receipt', () => {
    const { view } = editor(editing({ definition: { ...wake, delivery: 'receipt' }, repeat: { kind: 'one_shot' }, nextDueAt: iso(26, 9, 0) }))
    expect(view.queryByRole('radiogroup', { name: '반복' })).toBeNull()
    expect(view.getByRole('slider', { name: '실행 시각' })).toBeTruthy()
  })
})
