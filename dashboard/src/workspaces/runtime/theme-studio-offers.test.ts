// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { PaletteContributions, ThemeChoices } from '../../components/theme-choices'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { paletteLabel } from '../../lib/local-palettes'
import { PALETTE_EXAMPLES, type LocalPalette } from '../../lib/palette-format'
import { initUserPrefs, installPalette, resetUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { laneAddonsRelayData, laneAddonsRelayUnavailable } from '../../test-support/lane-addons-graphql'
import { ThemeStudioOffers } from './theme-studio-offers'
import { appendOlder, paletteStudios } from './theme-studio-results'
import { THEME_STUDIO_PACKAGE } from './theme-studio-contract'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from './types'

const latest = PALETTE_EXAMPLES.dark
const older = PALETTE_EXAMPLES.light
const instance = 'instance-morning'
const studio = {
  instance_id: instance, package: { id: THEME_STUDIO_PACKAGE }, title: 'Theme Studio', run_id: 'morning',
  binding: { sources: [], records: [] }, visibility: { kind: 'operator' },
}
const declaration = {
  ...studio, id: 'morning', enabled: true, source_path: 'morning.toml', source_revision: 'source',
  desired_revision: 'version', applied_revision: 'version', ui_category: null,
  application: { kind: 'applied' as const, instance_id: instance },
}
const worker = {
  ...studio, addon_id: THEME_STUDIO_PACKAGE, revision: '1', incarnation: 'this-turn',
  stopping: false, runtime_presence: 'live' as const, phase: { kind: 'attached' },
  configuration: { id: 'morning', revision: 'version' }, observation_seq: 1, rows_count: 2, action_schema: null,
}

function snapshot(palettes: readonly LocalPalette[], status: Record<string, unknown> = {}): LaneAddonsPayload {
  return {
    configuration: { directory: 'addons', complete: true, issues: [], declarations: [declaration] },
    instances: [worker], coverage: [],
    rows: [
      { lane_id: instance + '/themes/status', subject_id: 'studio', fields: {
        state: palettes.length ? 'published' : 'idle', reason: null, total: palettes.length,
        pending: 0, next_before: null, ...status,
      } },
      ...palettes.map(palette => ({ lane_id: instance + '/themes/palettes', subject_id: palette.id,
        title: palette.name, fields: { palette } })),
    ],
  }
}

let dispose: () => void
beforeEach(() => {
  localStorage.clear()
  resetUserPrefs()
  dispose = initUserPrefs()
  authSession.value = makeSignedInSession()
  bumpSessionEpoch()
})
afterEach(() => {
  cleanup()
  dispose()
  resetUserPrefs()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  resourceCache.clearAll()
})

function open(read: () => LaneAddonsPayload | null, olderPage?: (init?: RequestInit) => Promise<Response>) {
  const choose = vi.fn()
  const fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (parseGraphqlRequest(input, init)?.op === 'LaneAddonsRelayQuery') {
      const snapshot = read()
      return Response.json(snapshot ? laneAddonsRelayData(snapshot) : laneAddonsRelayUnavailable('unavailable'))
    }
    if (olderPage && String(input).endsWith('/lane-addons/operator')) return olderPage(init)
    throw new Error('Unexpected request ' + String(input))
  })
  vi.stubGlobal('fetch', fetch)
  render(html`
    <${PaletteContributions.Provider} value=${ThemeStudioOffers}>
      <${ThemeChoices} onChoose=${choose} />
    <//>
  `)
  return { choose, fetch }
}

async function expand() {
  fireEvent.click(await screen.findByText(/에이전트 팔레트/))
}

const group = (p: LocalPalette) => screen.findByRole('group', { name: paletteLabel(p) })

it('recovers a failed read on the next installation notice without retrying on unrelated events', async () => {
  const listeners = new Set<observer.ObserverListener>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
    listeners.add(listener)
    return () => { listeners.delete(listener) }
  })
  const notify = (dataset: string) => act(() => {
    const data = { type: 'workspace_dataset_changed', dataset, instance_id: instance }
    const frame = { event: 'message', data, id: null, raw: JSON.stringify(data) }
    resourceCache.invalidateTopics(observer.extractObserverTopics(frame))
    for (const listener of listeners) listener(frame)
  })
  let data: LaneAddonsPayload | null = null
  const { fetch } = open(() => data)
  await waitFor(() => expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('failed'))
  data = snapshot([latest])
  notify('scheduled_automation')
  expect(fetch).toHaveBeenCalledTimes(1)
  notify('lane_addons')
  await expand()
  await group(latest)
  expect(fetch).toHaveBeenCalledTimes(2)
  expect(userPrefs.value.palettes).toHaveLength(0)
})

it('adds new suggestions to the open chooser, copies only a chosen one and keeps it across removal', async () => {
  let data = snapshot([])
  const { choose } = open(() => data)
  await expand()
  await screen.findByText(/생성이 끝나면/)
  data = snapshot([latest, older])
  act(() => resourceCache.invalidateTopic('lane_addon'))
  const offer = await group(latest)
  expect(offer.querySelector('[data-palette-sample]')?.getAttribute('data-sample-scheme')).toBe('dark')
  expect(userPrefs.value.palettes).toHaveLength(0)
  expect(userPrefs.value.theme).toBe('dark')
  act(() => { updateUserPrefs({ contrast: 'high' }) })
  expect(offer.querySelector('[data-palette-sample]')).toBeNull()
  act(() => { updateUserPrefs({ contrast: 'normal' }) })
  fireEvent.click(within(offer).getByRole('button', { name: '저장하고 적용' }))
  expect(choose).toHaveBeenCalledTimes(1)
  expect(userPrefs.value.palettes).toEqual([latest])
  expect(document.documentElement.dataset.localPalette).toBe(latest.id)
  data = { configuration: null, instances: [], rows: [], coverage: [] }
  act(() => resourceCache.invalidateTopic('lane_addon'))
  await waitFor(() => expect(screen.queryByText(/에이전트 팔레트/)).toBeNull())
  expect(userPrefs.value.theme).toBe('palette:' + latest.id)
  fireEvent.click(screen.getByRole('button', { name: /어둡게.*기본/ }))
  expect(document.documentElement.dataset.localPalette).toBeUndefined()
  expect(userPrefs.value.theme).toBe('dark')
})

it('keeps a conflicting local file and saves the offer under an explicit new ID', async () => {
  const existing = { ...older, id: latest.id }
  expect(installPalette(existing).ok).toBe(true)
  open(() => snapshot([latest]))
  await expand()
  const offer = within(await group(latest))
  const save = offer.getByRole('button', { name: '저장하고 적용' })
  expect(save.hasAttribute('disabled')).toBe(true)
  fireEvent.input(offer.getByRole('textbox'), { target: { value: 'my-lagoon' } })
  fireEvent.click(save)
  expect(userPrefs.value.palettes).toEqual(expect.arrayContaining([existing, { ...latest, id: 'my-lagoon' }]))
  expect(userPrefs.value.theme).toBe('palette:my-lagoon')
})

it('paginates only on demand and does not show a rejected model reply as a new theme', async () => {
  const before = latest.id
  const operator = vi.fn(async (_init?: RequestInit) => Response.json({ kind: 'palette_page', palettes: [older], next_before: null }))
  open(() => snapshot([latest], { total: 2, next_before: before, state: 'rejected', reason: 'duplicate_id' }), operator)
  await expand()
  await screen.findByText(/이미 쓴 ID/)
  expect(operator).not.toHaveBeenCalled()
  fireEvent.click(screen.getByRole('button', { name: '다음' }))
  await group(older)
  expect(operator).toHaveBeenCalledTimes(1)
  const request = operator.mock.calls[0]?.[0]
  expect(JSON.parse(String(request?.body))).toEqual({
    mode: 'invoke', instance_id: instance, expected_incarnation: 'this-turn', arguments: { kind: 'palette_page', before },
  })
  fireEvent.click(screen.getByRole('button', { name: '이전' }))
  await group(latest)
  expect(screen.queryByRole('group', { name: paletteLabel(older) })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '다음' }))
  await group(older)
  expect(screen.queryByRole('group', { name: paletteLabel(latest) })).toBeNull()
  expect(operator).toHaveBeenCalledTimes(1)
  expect(userPrefs.value.palettes).toHaveLength(0)
})

function delayedPage() {
  let reply!: (response: Response) => void
  const pending = new Promise<Response>(resolve => { reply = resolve })
  const deliver = () => reply(Response.json({ kind: 'palette_page', palettes: [older], next_before: null }))
  return { pending, deliver }
}

it('keeps an in-flight cursor and a rename on its older page until the reader chooses new arrivals', async () => {
  const arrived = { ...latest, id: 'harbour', name: '밤 항구', base: 'city' } as const
  const newest = { ...latest, id: 'quilt', name: '밤 이불', base: 'stitch' } as const
  const existing = { ...latest, id: older.id }
  expect(installPalette(existing).ok).toBe(true)
  let data = snapshot([latest], { next_before: latest.id, total: 2 })
  const { pending, deliver } = delayedPage()
  const operator = vi.fn(() => pending)
  open(() => data, operator)
  await expand()
  await group(latest)
  fireEvent.click(screen.getByRole('button', { name: '다음' }))
  await waitFor(() => expect(operator).toHaveBeenCalledOnce())
  data = snapshot([arrived, latest], { next_before: latest.id, total: 3 })
  act(() => resourceCache.invalidateTopic('lane_addon'))
  await screen.findByRole('button', { name: '새 팔레트 1개 보기' })
  await act(async () => { deliver() })
  const input = within(await group(older)).getByRole<HTMLInputElement>('textbox')
  fireEvent.input(input, { target: { value: 'my-ripple' } })
  data = snapshot([newest, arrived, latest, older])
  act(() => resourceCache.invalidateTopic('lane_addon'))
  const reveal = await screen.findByRole('button', { name: '새 팔레트 2개 보기' })
  expect(within(await group(older)).getByRole('textbox')).toBe(input)
  expect(input.value).toBe('my-ripple')
  expect(screen.queryByRole('group', { name: paletteLabel(newest) })).toBeNull()
  fireEvent.click(reveal)
  await group(newest)
  expect(screen.queryByRole('button', { name: /새 팔레트/ })).toBeNull()
  expect(operator).toHaveBeenCalledOnce()
  expect(userPrefs.value.palettes).toEqual([existing])
})

it('discards an outstanding page on sign-out and makes no read for a non-operator', async () => {
  const { pending, deliver } = delayedPage()
  const requests: RequestInit[] = []
  open(() => snapshot([latest], { next_before: latest.id, total: 2 }), async init => {
    if (init) requests.push(init)
    return pending
  })
  await expand()
  fireEvent.click(await screen.findByRole('button', { name: '다음' }))
  await waitFor(() => expect(requests).toHaveLength(1))
  act(() => {
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'other' })
    bumpSessionEpoch()
  })
  await act(async () => { deliver() })
  expect(requests[0]?.signal?.aborted).toBe(true)
  expect(screen.queryByText(/에이전트 팔레트/)).toBeNull()
  expect(userPrefs.value.palettes).toHaveLength(0)
  cleanup()
  const { fetch } = open(() => snapshot([older]))
  expect(fetch).not.toHaveBeenCalled()
})

it('refuses stale installations, malformed rows, repeated IDs, unreadable colours and cursor cycles', () => {
  const ready = snapshot([latest])
  for (const changed of [{ stopping: true }, { visibility: { kind: 'shared' } },
    { binding: { sources: [] } }, { configuration: { id: 'morning', revision: 'retired' } }]) {
    expect(paletteStudios({ ...ready, instances: [{ ...worker, ...changed }] })).toHaveLength(0)
  }
  for (const malformed of [snapshot([latest, latest]), snapshot([{ ...latest, accent: 'url(bad)' }]),
    snapshot([latest], { total: 2, next_before: older.id }), snapshot([latest], { reason: 'invalid_result' })]) {
    expect(paletteStudios(malformed)[0]?.collection).toBeNull()
  }
  const first = { palettes: [latest], before: latest.id }
  for (const palettes of [[], [latest], [{ ...older, text: older.panel }], [{ ...older, extra: true }]]) {
    expect(appendOlder(first, 2, { kind: 'palette_page', palettes, next_before: null })).toBeNull()
  }
})
