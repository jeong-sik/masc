import { act, fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observedFailed, observedLoading, observedValue, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { READ_LATE_AFTER_MS } from '../../core/late-read'
import { REFRESH_MIN_BUSY_MS } from '../primitives/refresh-button'
import { ReadAgain, ReadState } from './read-state'

const UNREACHED: ApiError = { kind: 'network', status: null, code: null, message: '서버에 닿지 않습니다', retryable: true }
const FAILED = observedFailed(UNREACHED)

/** A list whose reads answer when the test says so. */
function mountList() {
  const answers: ((observation: Observed<unknown>) => void)[] = []
  function List() {
    const [observation, setObservation] = useState<Observed<unknown>>(FAILED)
    const reread = async () => {
      setObservation(observedLoading())
      setObservation(await new Promise<Observed<unknown>>((resolve) => { answers.push(resolve) }))
    }
    return html`
      <div>
        <button type="button">다음 일</button>
        <${ReadState} reads=${[{ label: '목록', observation, retained: observation.kind !== 'value' }]} onReread=${reread} />
      </div>
    `
  }
  render(html`<${List} />`)
  return {
    answer: (observation: Observed<unknown>) => act(async () => {
      answers.shift()?.(observation)
      // The label of the button stays up for a moment at the least.
      await vi.runAllTimersAsync()
    }),
  }
}

describe('ReadAgain', () => {
  beforeEach(() => { vi.useFakeTimers() })
  afterEach(() => { vi.useRealTimers() })
  const shown = () => screen.queryByTestId('read-again') !== null

  it('keeps a quick successful retry visible for the button’s busy interval without focus', async () => {
    const read = vi.fn(async () => {})
    function Toolbar() {
      const [observation, setObservation] = useState<Observed<unknown>>(FAILED)
      const retry = async () => {
        await read()
        setObservation(observedValue([]))
      }
      return html`<${ReadAgain} reads=${[observation]} onReread=${retry} />`
    }
    const view = render(html`<${Toolbar} />`)
    const target = view.getByRole('button')
    await act(async () => { fireEvent.click(target) })
    expect(document.activeElement).not.toBe(target)
    expect(read).toHaveBeenCalledOnce()
    await act(async () => { await vi.advanceTimersByTimeAsync(REFRESH_MIN_BUSY_MS - 1) })
    expect(view.getByRole('button')).toBe(target)
    expect(target.getAttribute('aria-busy')).toBe('true')
    await act(async () => { await vi.advanceTimersByTimeAsync(1) })
    expect(shown()).toBe(false)
  })

  it('stands while a read has failed, kept value or not, and while the first one stays out too long', () => {
    const reread = vi.fn(() => Promise.resolve())
    const view = render(html`<${ReadAgain} reads=${[observedValue([])]} onReread=${reread} />`)
    const after = (...reads: Observed<unknown>[]) => {
      view.rerender(html`<${ReadAgain} reads=${reads} onReread=${reread} />`)
      return shown()
    }
    expect(shown()).toBe(false)
    expect(after(observedValue([]), FAILED)).toBe(true)
    expect(after({ kind: 'value', data: [], stale: true, updatedAt: 0, refreshError: UNREACHED })).toBe(true)
    expect(after(observedLoading())).toBe(false)
    act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS) })
    expect(shown()).toBe(true)
    // A slow re-read of a value that is on screen offers nothing to press.
    expect(after(observedValue([], 0, true))).toBe(false)
    act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS) })
    expect(shown()).toBe(false)
  })
})

const button = () => screen.getByRole('button', { name: /^다시 읽기/ })
const strip = () => screen.queryByTestId('read-state')

describe('ReadState', () => {
  beforeEach(() => { vi.useFakeTimers() })
  afterEach(() => { vi.useRealTimers() })

  it('keeps the button under the focus while it reads, and until the focus leaves it once the read answered', async () => {
    const list = mountList()
    const pressed = button()
    pressed.focus()
    await act(async () => { fireEvent.click(pressed) })
    expect(document.activeElement).toBe(pressed)
    expect(strip()?.textContent).toContain('목록 불러오는 중')

    await list.answer(observedValue([]))
    expect(document.activeElement).toBe(pressed)
    expect(screen.getByRole('status').textContent).toBe('다시 읽었습니다.')

    act(() => { screen.getByRole('button', { name: '다음 일' }).focus() })
    expect(strip()).toBeNull()
  })

  it('says why again when the read it was asked for fails too', async () => {
    const list = mountList()
    const pressed = button()
    pressed.focus()
    await act(async () => { fireEvent.click(pressed) })
    expect(screen.queryByRole('alert')).toBeNull()

    await list.answer(FAILED)
    expect(screen.getByRole('alert').textContent).toContain('서버에 닿지 않습니다')
    expect(document.activeElement).toBe(pressed)
  })

  it('goes once the read answered, when the person has moved on', async () => {
    const list = mountList()
    button().focus()
    await act(async () => { fireEvent.click(button()) })
    act(() => { screen.getByRole('button', { name: '다음 일' }).focus() })
    expect(strip()).not.toBeNull()
    await list.answer(observedValue([]))
    expect(strip()).toBeNull()
  })
})
