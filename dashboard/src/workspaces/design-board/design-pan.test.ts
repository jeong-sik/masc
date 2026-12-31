// The drafts lie on a mat: whoever moves across comes past their edges and to the drafts that did not fit.

import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designQuestionLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const WIDTH = 1200
const HEIGHT = 800
const PAGE = { width: 1000, height: 4000 }
const DRAFTS = [1, 2, 3, 4]

const originalFetch = globalThis.fetch
let count = 0

beforeEach(() => {
  authSession.value = makeSignedInSession()
  vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(WIDTH)
  vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(WIDTH)
  vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(HEIGHT)
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

async function openFour() {
  const installation = `pan-${count += 1}`
  const shots = (n: number): readonly Shot[] =>
    [{ frame: '1000', ...PAGE, picture: String(n).repeat(64), glance: String(n).repeat(64) }]
  const studio = designStudio({
    installation,
    designs: [{
      design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['1000'],
      drafts: DRAFTS.map(n => aDraft(n, shots(n))),
      rounds: [aRound('slow-bread', 1, Object.fromEntries(DRAFTS.map(n => [n, shots(n)])), DRAFTS)],
    }],
  })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) return Response.json(studio.addons())
    return await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  resetRouterForTests(designQuestionLink(installation, { design: 'slow-bread', round: 1 }))
  render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${installation} />`)
  const stage = await screen.findByRole('region', { name: '시안' })
  const pane = (draft: number) => stage.querySelector<HTMLElement>(`figure[data-draft="${draft}"]`)!
  const mat = () => parseFloat(stage.querySelector<HTMLElement>('.db-lying')!.style.marginLeft)
  /** Where the page of a draft lies in the window of the stage, across. */
  const seen = (draft: number) => {
    const { left, width } = pane(draft).style, sheet = parseFloat(pane(draft).querySelector<HTMLElement>('.db-sheet')!.style.width)
    const middle = mat() + parseFloat(left) + parseFloat(width) / 2 - stage.scrollLeft
    return { from: Math.round(middle - sheet / 2), to: Math.round(middle + sheet / 2) }
  }
  const move = (left: number) => {
    stage.scrollLeft = left
    fireEvent.scroll(stage)
  }
  const press = (name: string) => { fireEvent.click(screen.getByRole('button', { name })) }
  return { stage, pane, seen, move, press }
}

it('opens with the drafts that fit, and lets the person move on to the others and past the edge', async () => {
  const { stage, pane, seen, move, press } = await openFour()
  expect([1, 2].map(seen)).toEqual([{ from: 0, to: 600 }, { from: 600, to: 1200 }])
  expect(seen(3).from).toBeGreaterThanOrEqual(WIDTH)
  expect([1, 2, 3, 4].map(n => pane(n).hasAttribute('inert'))).toEqual([false, false, true, true])

  const start = stage.scrollLeft
  move(start + 900)
  expect(seen(3)).toEqual({ from: 300, to: 900 })
  // A pin can be left on what is in sight.
  expect(pane(3).hasAttribute('inert')).toBe(false)

  // As far as this the first draft goes to the right, with nothing but the mat beside it.
  move(0)
  expect(seen(1)).toEqual({ from: WIDTH / 2, to: WIDTH / 2 + 600 })

  press('확대 맞춤')
  expect(stage.scrollLeft).toBe(start)
  expect([1, 2].map(seen)).toEqual([{ from: 0, to: 600 }, { from: 600, to: 1200 }])
})

it('shows all of every draft at once, and goes back to the one the person moved to', async () => {
  const { stage, pane, seen, move, press } = await openFour()
  press('확대 전체')
  const all = DRAFTS.map(seen)
  expect(all[0]!.from).toBeGreaterThan(0)
  expect(all.at(-1)!.to).toBeLessThan(WIDTH)
  expect(all.every((one, index) => index === 0 || one.from >= all[index - 1]!.to)).toBe(true)
  expect(parseFloat(pane(4).querySelector<HTMLElement>('.db-sheet')!.style.height)).toBeLessThan(HEIGHT)
  expect(DRAFTS.every(n => !pane(n).hasAttribute('inert'))).toBe(true)

  // A key makes them larger around the middle of the stage. A press on a draft in the row brings that one there.
  press('4번 보기')
  press('확대 100%')
  expect(seen(4)).toEqual({ from: 100, to: 1100 })

  move(stage.scrollLeft - 1000)
  expect(seen(3)).toEqual({ from: 100, to: 1100 })
  press('확대 맞춤')
  expect(pane(3).hasAttribute('inert')).toBe(false)
  expect(seen(3)).toEqual({ from: 0, to: 600 })
})
