import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { ok } from '../../lib/result'
import { aDraft } from '../../test-support/design-worker'
import type { DesignPage, Draft } from './design-answers'
import { openLine } from './design-line'
import { LOOKS_AGAIN_MS, openStore } from './design-store'

beforeEach(() => { vi.useFakeTimers() })
afterEach(() => { vi.useRealTimers() })

it('looks again while a draft that somebody has before them is being drawn', async () => {
  let state: Draft['state'] = 'drawing'
  const post = vi.fn(async () => {
    const result: DesignPage = {
      design: 'bakery', brief: '', lang: 'ko', frames: ['390'], owner: 'oven', readers: [],
      drafts: [aDraft(1, [], { state })], rounds: [], pins: [], releases: [],
    }
    return ok({ status: 'confirmed', result })
  })
  const store = openStore(openLine(post))
  const shown = () => {
    const known = store.design('bakery').value
    return known.kind === 'known' ? known.value.drafts.map(draft => draft.state) : known.kind
  }

  store.watchDesign('bakery')()
  await vi.advanceTimersByTimeAsync(2 * LOOKS_AGAIN_MS)
  expect(post).toHaveBeenCalledTimes(1)

  const leave = store.watchDesign('bakery')
  await vi.advanceTimersByTimeAsync(LOOKS_AGAIN_MS)
  expect(shown()).toEqual(['drawing'])
  state = 'drawn'
  await vi.advanceTimersByTimeAsync(LOOKS_AGAIN_MS)
  expect(shown()).toEqual(['drawn'])

  post.mockClear()
  await vi.advanceTimersByTimeAsync(2 * LOOKS_AGAIN_MS)
  expect(post).not.toHaveBeenCalled()
  leave()
})
