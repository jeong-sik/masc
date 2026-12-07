import { act, render } from '@testing-library/react'
import { useState } from 'react'
import { describe, expect, it } from 'vitest'
import { h } from './html'
import { useEagerState, type SetEagerState } from './eager-state'

describe('useEagerState', () => {
  it('runs each updater inside the setter, against the newest value', () => {
    let set!: SetEagerState<number>
    let latest!: { readonly current: number }
    function Counter() {
      const [count, setCount, latestCount] = useEagerState(0)
      set = setCount
      latest = latestCount
      return h('output', null, String(count))
    }
    const view = render(h(Counter, {}))

    const seen: number[] = []
    act(() => {
      set((prev) => { seen.push(prev); return prev + 1 })
      set((prev) => { seen.push(prev); return prev + 1 })
      // Nothing is rendered yet, and both updaters have run.
      expect(view.container.textContent).toBe('0')
      expect(seen).toEqual([0, 1])
      expect(latest.current).toBe(2)
    })
    expect(view.container.textContent).toBe('2')
  })

  it('differs from useState, which leaves the second updater for the render', () => {
    let set!: (next: (prev: number) => number) => void
    function Counter() {
      const [count, setCount] = useState(0)
      set = setCount
      return h('output', null, String(count))
    }
    render(h(Counter, {}))

    const seen: number[] = []
    act(() => {
      set((prev) => { seen.push(prev); return prev + 1 })
      set((prev) => { seen.push(prev); return prev + 1 })
      expect(seen).toEqual([0])
    })
    expect(seen).toEqual([0, 1])
  })

  it('keeps a state that is a function as a value', () => {
    const first = (): string => 'first'
    const second = (): string => 'second'
    let set!: SetEagerState<() => string>
    function Named() {
      const [name, setName] = useEagerState<() => string>(() => first)
      set = setName
      return h('output', null, name())
    }
    const view = render(h(Named, {}))
    expect(view.container.textContent).toBe('first')
    act(() => { set(() => second) })
    expect(view.container.textContent).toBe('second')
  })
})
