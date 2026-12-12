// @vitest-environment jsdom

import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ScheduleActionDialog } from './schedule-editor'

afterEach(cleanup)

function editor() {
  const send = vi.fn(async (_body: Record<string, unknown>) => {})
  const close = vi.fn()
  const show = (busy = false, error: string | null = null) => html`
    <${ScheduleActionDialog} dialog=${{ kind: 'create' }} defaultKeeper="reporter" keepers=${['reporter']}
      busy=${busy} error=${error} onSubmit=${send} onClose=${close} />
  `
  const view = render(show())
  const form = view.container.querySelector('form')!
  const field = (name: string) => form.elements.namedItem(name) as HTMLInputElement
  const prompt = field('message')
  const submit = form.querySelector('button[type="submit"]')!
  const repeat = view.getByRole('combobox', { name: '반복' })
  fireEvent.change(repeat, { target: { value: 'daily' } })
  return { view, form, show, field, prompt, send, close, submit, repeat }
}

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

  it('drops the old rule error on a change of timing and keeps the next-run hint with the date', () => {
    const { form, field, repeat, prompt, send, view } = editor()
    fireEvent.change(prompt, { target: { value: '확인' } })
    fireEvent.change(repeat, { target: { value: 'cron' } })
    expect(document.getElementById(field('first_due').getAttribute('aria-describedby')!)).not.toBeNull()
    fireEvent.change(field('cron'), { target: { value: '  ' } })
    fireEvent.submit(form)
    expect(document.activeElement).toBe(field('cron'))
    expect(send).not.toHaveBeenCalled()
    fireEvent.change(repeat, { target: { value: 'daily' } })
    expect(view.queryByRole('alert')).toBeNull()
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledWith(expect.objectContaining({ recurrence_kind: 'daily' }))
  })

  it('keeps separate drafts for each repeat mode and submits only the selected rule', () => {
    const { form, field, repeat, prompt, send } = editor()
    const change = (control: HTMLElement, value: string) => fireEvent.change(control, { target: { value } })
    change(prompt, '확인')
    change(field('daily'), '13:13:11')
    change(field('zone'), 'Asia/Seoul')
    change(repeat, 'cron')
    expect(field('cron').value).toBe('')
    change(field('cron'), '0 7 * * *')
    change(repeat, 'interval')
    change(field('interval'), '240')
    change(repeat, 'daily')
    expect(field('daily').value).toBe('13:13:11')
    expect(field('zone').value).toBe('Asia/Seoul')
    fireEvent.submit(form)
    expect(send).toHaveBeenCalledWith({
      keeper_name: 'reporter', message: '확인', recurrence_kind: 'daily',
      recurrence_timezone: 'Asia/Seoul', recurrence_hour: 13, recurrence_minute: 13, recurrence_second: 11,
    })
    change(repeat, 'interval')
    expect(field('interval').value).toBe('240')
    change(repeat, 'cron')
    expect(field('cron').value).toBe('0 7 * * *')
    fireEvent.submit(form)
    expect(send).toHaveBeenLastCalledWith({
      keeper_name: 'reporter', message: '확인', recurrence_kind: 'cron',
      recurrence_timezone: 'Asia/Seoul', recurrence_cron: '0 7 * * *',
    })
  })
})
