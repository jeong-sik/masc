// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { ConfirmButton } from './confirm-button'

afterEach(cleanup)

describe('ConfirmButton', () => {
  const onConfirm = vi.fn<() => void>()
  const asking = (question: string | null, isWaiting = false) => html`
    <${ConfirmButton} label="초안 삭제" question=${question} className="btn-ghost" isWaiting=${isWaiting} onConfirm=${onConfirm}>삭제<//>
  `
  const button = () => screen.getByRole('button', { name: '초안 삭제' })
  const question = () => screen.queryByRole('dialog', { name: '초안 삭제' })
  const press = (name: string) => fireEvent.click(within(question()!).getByRole('button', { name }))

  afterEach(() => onConfirm.mockReset())

  it('says what is lost and acts only after a yes, with the focus back on it', () => {
    render(asking('초안이 사라집니다.'))
    fireEvent.click(button())
    expect(question()!.textContent).toContain('초안이 사라집니다.')
    expect(onConfirm).not.toHaveBeenCalled()

    press('취소')
    expect(question()).toBeNull()
    expect(onConfirm).not.toHaveBeenCalled()
    expect(document.activeElement).toBe(button())

    fireEvent.click(button())
    press('삭제')
    expect(onConfirm).toHaveBeenCalledTimes(1)
    expect(question()).toBeNull()
    expect(document.activeElement).toBe(button())
  })

  it('acts at once when nothing is lost', () => {
    render(asking(null))
    fireEvent.click(button())
    expect(question()).toBeNull()
    expect(onConfirm).toHaveBeenCalledTimes(1)
  })

  it('takes no press while it waits, nor a yes to a question that was open by then', () => {
    const view = render(asking('초안이 사라집니다.', true))
    fireEvent.click(button())
    expect(question()).toBeNull()

    view.rerender(asking('초안이 사라집니다.'))
    fireEvent.click(button())
    view.rerender(asking('초안이 사라집니다.', true))
    press('삭제')
    expect(onConfirm).not.toHaveBeenCalled()

    view.rerender(asking(null, true))
    fireEvent.click(button())
    expect(onConfirm).not.toHaveBeenCalled()
  })

  it('prevents repeated Enter keydown on both direct and dialog confirm buttons', () => {
    const view = render(asking('초안이 사라집니다.'))
    fireEvent.click(button())
    const confirmBtn = within(question()!).getByRole('button', { name: '삭제' })
    const repeatDialogEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    confirmBtn.dispatchEvent(repeatDialogEnter)
    expect(repeatDialogEnter.defaultPrevented).toBe(true)
    const freshDialogEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: false, bubbles: true, cancelable: true })
    confirmBtn.dispatchEvent(freshDialogEnter)
    expect(freshDialogEnter.defaultPrevented).toBe(false)

    view.rerender(asking(null))
    const directBtn = button()
    const repeatDirectEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
    directBtn.dispatchEvent(repeatDirectEnter)
    expect(repeatDirectEnter.defaultPrevented).toBe(true)
  })
})
