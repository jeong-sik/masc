import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { aDraft } from '../../test-support/design-worker'
import type { Card, DesignPage, Draft } from './design-answers'
import { openLine } from './design-line'
import { LOOKS_AGAIN_MS, openStore } from './design-store'

beforeEach(() => { vi.useFakeTimers() })
afterEach(() => { vi.useRealTimers() })

it('drops earlier pages when the account loses access in the middle of a refresh', async () => {
  let allowed = true
  const page: DesignPage = {
    design: 'bakery', brief: '', lang: 'ko', frames: ['390'], owner: 'oven', readers: [],
    drafts: [aDraft(1, [])], rounds: [], pins: [], releases: [],
  }
  const store = openStore(openLine(async ({ offset }) => {
    if (allowed) return ok({ status: 'confirmed', result: page })
    if (!offset) return ok({ status: 'confirmed', result: { ...page, next_offset: 1 } })
    return err<ApiError>({ kind: 'forbidden', status: 403, code: null, message: 'Access denied', retryable: false })
  }))
  const reading = store.design(page.design)
  await store.readDesign(page.design)
  expect(reading.value.kind).toBe('known')
  allowed = false
  await store.readDesign(page.design)
  expect(reading.value.kind).toBe('failed')
  store.amend(page.design, () => { throw new Error('A late edit cannot revive a forbidden design') })
  expect(reading.value.kind).toBe('failed')
  allowed = true
  await store.readDesign(page.design)
  expect(reading.value.kind).toBe('known')
})

it('discards a stale reading without claiming that a pending act was refused', async () => {
  const line = openLine(async () => err<ApiError>({
    kind: 'epoch_stale', status: null, code: null, message: 'Session changed', retryable: false,
  }))
  expect((await line.read('design', { design: 'bakery' })).discardPrevious).toBe(true)
  expect((await line.act('unpin', { design: 'bakery', id: 1 })).kind).toBe('lost')
})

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

it('shows at once what a person put into a project, and no reading that began before that', async () => {
  const card = (design: string, project?: string): Card =>
    ({ design, project, brief: '', owner: 'oven', drafts: 1, last: aDraft(1, []), release: null, at: 1 })
  let project: string | undefined
  let answer = () => {}
  const post = vi.fn(() => {
    const designs = [card('slow-bread', project), card('order-desk')]
    return new Promise<Result<unknown, ApiError>>(resolve => {
      answer = () => resolve(ok({ status: 'confirmed', result: { waiting: [], cards: {}, designs } }))
    })
  })
  const store = openStore(openLine(post))
  const inside = () => {
    const front = store.front.value
    return front.kind === 'known' ? front.value.designs.filter(one => one.project !== undefined).map(({ design }) => design) : front.kind
  }
  const arrive = async () => { answer(); await vi.advanceTimersByTimeAsync(0) }
  const leave = store.watchFront()
  await vi.advanceTimersByTimeAsync(0)
  await arrive()
  expect(inside()).toEqual([])

  store.refresh()
  await vi.advanceTimersByTimeAsync(0)
  project = '동네 빵집'
  store.arranged({ project, into: ['slow-bread'], out: [] })
  expect(inside()).toEqual(['slow-bread'])
  await arrive()
  expect(inside()).toEqual(['slow-bread'])
  // It reads once more, and that answer knows.
  expect(post).toHaveBeenCalledTimes(3)
  await arrive()
  expect(inside()).toEqual(['slow-bread'])
  leave()
})

it('reads a project at once that somebody has before them when designs are put into it', async () => {
  const project = '동네 빵집'
  let inside = ['slow-bread']
  const store = openStore(openLine(async () => ok({ status: 'confirmed', result: {
    project, keepers: ['oven'], designs: inside.map(design => ({ design, draft: 1, state: 'drawn', shots: [] })), foundations: [], parts: [],
  } })))
  const shown = () => {
    const known = store.project(project).value
    return known.kind === 'known' ? known.value.designs.map(({ design }) => design) : known.kind
  }
  const leave = store.watchProject(project)
  await vi.advanceTimersByTimeAsync(0)
  expect(shown()).toEqual(['slow-bread'])

  inside = ['slow-bread', 'order-desk']
  store.arranged({ project, into: ['order-desk'], out: [] })
  await vi.advanceTimersByTimeAsync(0)
  expect(shown()).toEqual(inside)
  leave()
})
