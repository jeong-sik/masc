import { cleanup, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { makeAccount, makeService, makeSettings } from '../../test-support/model-settings'
import { modelsRead } from './models-read'
import { useReturns } from './use-returns'

const ANSWERED = 1_800_000_000
const HOUR = 3_600
const backAt = ANSWERED + 120
const settings = makeSettings({
  services: [makeService('codex', [makeAccount('a', 0, { standing: { state: 'DEFERRED', cause: 'WINDOW', until: { at: backAt, by: 'PROVIDER' } } })])],
})
const wait = (seconds: number) => { vi.advanceTimersByTime(seconds * 1000) }
const stopClock = (at: number) => { vi.useFakeTimers({ now: at * 1000 }) }
const spyOnReads = () => vi.spyOn(modelsRead, 'refresh').mockReturnValue(new Promise(() => {}))
let reads: ReturnType<typeof spyOnReads>

beforeEach(() => { reads = spyOnReads() })
afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.restoreAllMocks()
})

it.each([['right', 0], ['an hour ahead', HOUR], ['an hour behind', -HOUR]])('reads again when an account is due back, on a clock that is %s', (_, wrong) => {
  stopClock(ANSWERED + wrong)
  renderHook(() => { useReturns(settings, ANSWERED) })
  wait(119)
  expect(reads).not.toHaveBeenCalled()
  wait(3)
  expect(reads).toHaveBeenCalledTimes(1)
})

it('does not go on asking about a time that had passed when the server answered', () => {
  stopClock(ANSWERED)
  const { rerender } = renderHook(({ answered }) => { useReturns(settings, answered) }, { initialProps: { answered: ANSWERED } })
  wait(122)
  rerender({ answered: backAt + 1 })
  wait(HOUR)
  expect(reads).toHaveBeenCalledTimes(1)
})
