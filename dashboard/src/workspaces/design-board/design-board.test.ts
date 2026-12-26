// The board shows what the design studio of its installation keeps.

import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designBoardPath } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, type Between, type KeptDesign } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { readLaneAddons } from '../runtime/addon-address'
import { LANE_ADDONS_CACHE_KEY } from '../runtime/types'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]
const lotOf = (order: readonly number[]) => Object.fromEntries(order.map(n => [n, shot(n)]))

let board: string
let count = 0
let between: Between
let installed: boolean
let starting: boolean
let studio: ReturnType<typeof designStudio>

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `studio-${count += 1}`
  between = () => undefined
  installed = true
  starting = false
  const drafts = [5, 4, 3, 2, 1].map(n => aDraft(n, shot(n)))
  const bread: KeptDesign = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'], drafts,
    rounds: [aRound('slow-bread', 3, lotOf([4, 2, 5]), [4, 2, 5])],
  }
  studio = designStudio({ designs: [bread], installation: board, between: (path, body) => between(path, body) })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (isLaneAddonsRelayUrl(url)) {
      const addons = installed && !starting ? studio.addons() : laneAddonsRelayData({
        configuration: {
          directory: '/ws/.masc/lane-addons', complete: true, issues: [],
          declarations: installed ? [{
            id: board, source_path: `/ws/.masc/lane-addons/${board}.toml`, enabled: true,
            application: { kind: 'starting' },
          }] : [],
        },
      })
      return new Response(JSON.stringify(addons), { headers: { 'Content-Type': 'application/json' } })
    }
    return await studio.fetch(url, init) ?? new Response('{}', { headers: { 'Content-Type': 'application/json' } })
  }) as typeof fetch
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

function openAt(link: string) {
  resetRouterForTests(link)
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}

it('reads the studio again when asked, after a reading that failed', async () => {
  let down = true
  between = (path) => {
    if (!down || !path.endsWith('/operator')) return undefined
    throw new TypeError('Failed to fetch')
  }
  openAt(designBoardPath(board))
  await screen.findByRole('alert')
  down = false
  fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('goes on with the worker that runs after a restart', async () => {
  openAt(designBoardPath(board))
  await screen.findByRole('heading', { name: '볼 것' })
  cleanup()
  studio.restart()
  openAt(designBoardPath(board))
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
})

it('finds the worker when its start invalidates the plugin list', async () => {
  const incarnations: unknown[] = []
  between = (path, body) => {
    if (path.endsWith('/operator')) incarnations.push(body.expected_incarnation)
    return undefined
  }
  starting = true
  openAt(designBoardPath(board))
  await screen.findByText('디자인 스튜디오를 찾고 있습니다.')
  await vi.waitFor(() => {
    expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('value')
  })
  studio.restart()
  starting = false
  act(() => { resourceCache.invalidateTopic('lane_addon') })

  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
  expect(new Set(incarnations)).toEqual(new Set(['2']))
})

it('closes the uninstalled board and reads only the new worker after reinstalling', async () => {
  const incarnations: unknown[] = []
  between = (path, body) => {
    if (path.endsWith('/operator')) incarnations.push(body.expected_incarnation)
    return undefined
  }
  openAt(designBoardPath(board))
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
  expect(incarnations).toContain('1')
  incarnations.length = 0

  installed = false
  await act(async () => { await readLaneAddons('manual') })
  expect(screen.getByRole('alert').textContent).toBe('디자인 스튜디오가 켜져 있지 않습니다.')
  expect(screen.getByRole('link', { name: '플러그인 보기' })).toBeTruthy()
  expect(screen.queryByRole('heading', { name: '볼 것' })).toBeNull()
  expect(incarnations).toEqual([])

  studio.restart()
  installed = true
  await act(async () => { await readLaneAddons('manual') })
  await screen.findByText('어느 쪽이 가게 앞 같으세요?')
  expect(new Set(incarnations)).toEqual(new Set(['2']))
})
