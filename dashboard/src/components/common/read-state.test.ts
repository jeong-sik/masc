import { act, fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observedFailed, observedLoading, observedValue, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ReadState } from './read-state'

const FAILED = observedFailed({ kind: 'network', status: null, code: null, message: '서버에 닿지 않습니다', retryable: true })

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
