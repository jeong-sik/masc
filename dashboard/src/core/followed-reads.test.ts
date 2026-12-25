import { act, render } from '@testing-library/react'
import { createElement } from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { WORK_READ_COALESCE_MS } from '../config/constants'
import { useFollowedReads } from './followed-reads'
import * as observer from './observer'
import type { ServerRead } from './observer-notice'

const READS: readonly ServerRead[] = ['goals']

describe('useFollowedReads', () => {
  afterEach(() => {
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('says whether a notice named the change or the stream may have missed one', async () => {
    vi.useFakeTimers()
    const listeners = new Set<observer.ObserverListener>()
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const causes: string[] = []
    function Screen() {
      useFollowedReads(READS, (cause) => { causes.push(cause) })
      return null
    }
    render(createElement(Screen))

    const notice = { type: 'workspace_dataset_changed', dataset: 'goals' }
    for (const listener of listeners) {
      listener({ id: '1', event: 'message', data: notice, raw: JSON.stringify(notice) })
      listener({ id: '2', event: 'message', data: notice, raw: JSON.stringify(notice) })
    }
    await act(() => vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS))
    expect(causes).toEqual(['changed'])

    act(() => { observer.rereadMountedViews() })
    expect(causes).toEqual(['changed', 'maybe_behind'])
  })
})
