import { act } from '@testing-library/react'
import { vi } from 'vitest'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import * as observer from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'

// Drive the same observer callbacks as a notice burst. Advance the shared
// coalescing delay, leaving HTTP promises under each scenario's control.
export function turnNotices() {
  const listeners = new Set<observer.ObserverListener>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  })
  return async (...keepers: string[]) => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => {
        const frames = keepers.map(name => observer.observerFrame('message', JSON.stringify({
          type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
          topic: 'keeper_turns', scope: ['keeper', name],
        })))
        resourceCache.invalidateTopics(new Set(frames.flatMap(frame => observer.extractObserverTopics(frame))))
        for (const frame of frames) for (const listen of listeners) listen(frame)
        await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS)
      })
    } finally {
      vi.useRealTimers()
    }
  }
}
