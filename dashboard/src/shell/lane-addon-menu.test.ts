// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resourceCache, sessionEpoch } from '../core'
import { authSession, bootstrapAuthSession } from '../core/auth'
import { makeSignedInSession, makeSignedOutSession } from '../test-support/auth-session'
import {
  LANE_ADDON_CATEGORIES,
  groupLaneAddonMenuEntries,
  laneAddonMenu,
  laneAddonMenuEntriesFromInspect,
  resetLaneAddonMenuForTests,
  startLaneAddonMenu,
} from './lane-addon-menu'

const declaration = (overrides: Record<string, unknown>) => ({
  id: 'decl',
  source_path: '/x/lane.toml',
  enabled: true,
  instance_id: 'inst',
  title: 'Add-on',
  application: { kind: 'applied', instance_id: 'inst' },
  ...overrides,
})

describe('laneAddonMenuEntriesFromInspect', () => {
  it('reads declarations with the installation id, live instance and category', () => {
    const entries = laneAddonMenuEntriesFromInspect({
      declarations: [
        declaration({ id: 'memory', instance_id: 'worker-1', ui_category: 'memory_judgment', title: 'Librarian' }),
        declaration({ id: 'studio', instance_id: null, ui_category: 'voice_media', title: 'Music Studio' }),
      ],
    })
    expect(entries).toEqual([
      { installationId: 'memory', instanceId: 'worker-1', title: 'Librarian', uiCategory: 'memory_judgment', enabled: true, live: true },
      { installationId: 'studio', instanceId: null, title: 'Music Studio', uiCategory: 'voice_media', enabled: true, live: false },
    ])
  })

  it('treats an unknown or missing category as uncategorized and never guesses from the id', () => {
    const entries = laneAddonMenuEntriesFromInspect({
      declarations: [declaration({ id: 'browser-lane', ui_category: 'Browser' }), declaration({ id: 'memory_judgment' })],
    })
    expect(entries.map((e) => e.uiCategory)).toEqual(['uncategorized', 'uncategorized'])
  })

  it('yields no entries for a null or absent configuration and skips malformed rows', () => {
    expect(laneAddonMenuEntriesFromInspect(null)).toEqual([])
    expect(laneAddonMenuEntriesFromInspect({})).toEqual([])
    const entries = laneAddonMenuEntriesFromInspect({
      declarations: [null, 'x', { source_path: 'y' }, declaration({ id: 'ok' })],
    })
    expect(entries.map((e) => e.installationId)).toEqual(['ok'])
  })
})

describe('groupLaneAddonMenuEntries', () => {
  it('groups in the server category order with the uncategorized tail and omits empty groups', () => {
    const groups = groupLaneAddonMenuEntries(
      laneAddonMenuEntriesFromInspect({
        declarations: [
          declaration({ id: 'a', ui_category: 'analysis', title: 'A' }),
          declaration({ id: 'b', title: 'B' }),
          declaration({ id: 'c', ui_category: 'browser', title: 'C' }),
          declaration({ id: 'd', ui_category: 'analysis', title: 'D' }),
        ],
      }),
    )
    expect(groups.map((g) => g.category)).toEqual(['browser', 'analysis', 'uncategorized'])
    expect(groups.find((g) => g.category === 'analysis')?.entries.map((e) => e.installationId)).toEqual(['a', 'd'])
    expect(groups.find((g) => g.category === 'uncategorized')?.label).toBe('기타')
    expect(groups[0]?.label).toBe('브라우저')
    expect(LANE_ADDON_CATEGORIES).toHaveLength(6)
  })
})

describe('startLaneAddonMenu', () => {
  beforeEach(() => {
    resetLaneAddonMenuForTests()
    sessionEpoch.value += 1
    resourceCache.clearAll()
  })
  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('publishes groups from GET /api/v1/lane-addons and re-reads only on a new epoch', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const payload = {
      configuration: {
        directory: '/x',
        complete: true,
        issues: [],
        declarations: [declaration({ id: 'memory', ui_category: 'memory_judgment', title: 'Librarian' })],
      },
      instances: [],
    }
    const spy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(JSON.stringify(payload), { status: 200, headers: { 'content-type': 'application/json' } }),
    )
    startLaneAddonMenu()
    expect(laneAddonMenu.value.kind).toBe('loading')
    await vi.waitFor(() => {
      expect(laneAddonMenu.value.kind).toBe('value')
    })
    expect(spy).toHaveBeenCalledTimes(1)
    expect(String(spy.mock.calls[0]?.[0])).toContain('/api/v1/lane-addons')
    expect(laneAddonMenu.value.groups.map((g) => g.category)).toEqual(['memory_judgment'])
    expect(laneAddonMenu.value.groups[0]?.entries[0]?.installationId).toBe('memory')
    expect(laneAddonMenu.value.groups[0]?.entries[0]?.title).toBe('Librarian')
    // A second start in the same epoch neither re-reads nor resets the menu.
    startLaneAddonMenu()
    expect(laneAddonMenu.value.kind).toBe('value')
    expect(spy).toHaveBeenCalledTimes(1)
  })

  it('reads the menu once the session check that was still probing ends in the same epoch', async () => {
    // The top bar first renders while the session check is still probing, and
    // probing -> signed_in keeps the epoch. A reload on #/runtime/addons lost
    // the menu this way on 0.83.28 (#56660).
    authSession.value = { kind: 'probing' }
    const spy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(
        JSON.stringify({
          configuration: {
            directory: '/x',
            complete: true,
            issues: [],
            declarations: [declaration({ id: 'memory', ui_category: 'memory_judgment' })],
          },
          instances: [],
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      ),
    )
    startLaneAddonMenu()
    expect(spy).not.toHaveBeenCalled()
    expect(laneAddonMenu.value).toEqual({ kind: 'value', groups: [] })

    const epoch = sessionEpoch.value
    authSession.value = makeSignedInSession({ role: 'admin' })
    startLaneAddonMenu()
    expect(sessionEpoch.value).toBe(epoch)
    await vi.waitFor(() => {
      expect(laneAddonMenu.value.groups.map((g) => g.category)).toEqual(['memory_judgment'])
    })
    expect(spy).toHaveBeenCalledTimes(1)
  })

  it('keeps the menu empty when a member read finishes after the session becomes unavailable', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const epoch = sessionEpoch.value
    let finishRead!: (response: Response) => void
    const response = new Promise<Response>((resolve) => { finishRead = resolve })
    const fetchAddons = vi.spyOn(globalThis, 'fetch').mockReturnValue(response)
    startLaneAddonMenu()
    expect(fetchAddons).toHaveBeenCalledTimes(1)

    await bootstrapAuthSession({ fetchImpl: vi.fn().mockResolvedValue(new Response(null, { status: 503 })) })
    expect(authSession.value.kind).toBe('unavailable')
    expect(sessionEpoch.value).toBe(epoch)
    startLaneAddonMenu()

    finishRead(new Response(
      JSON.stringify({
        configuration: {
          directory: '/x',
          complete: true,
          issues: [],
          declarations: [declaration({ id: 'memory', ui_category: 'memory_judgment' })],
        },
        instances: [],
      }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    ))
    await vi.waitFor(() => {
      expect(resourceCache.peek('runtime:lane-addons')?.kind).toBe('value')
    })
    expect(laneAddonMenu.value).toEqual({ kind: 'value', groups: [] })
    expect(fetchAddons).toHaveBeenCalledTimes(1)
  })

  it('publishes no groups while signed out without reading the network', () => {
    authSession.value = makeSignedOutSession()
    const spy = vi.spyOn(globalThis, 'fetch')
    startLaneAddonMenu()
    expect(spy).not.toHaveBeenCalled()
    expect(laneAddonMenu.value).toEqual({ kind: 'value', groups: [] })
  })

  it('rejects an invalid declaration even when the menu reads before the Add-ons tab', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const payload = {
      configuration: {
        directory: '/x',
        complete: true,
        issues: [],
        declarations: [declaration({ application: { kind: 'unexpected' } })],
      },
      instances: [],
    }
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(
      new Response(JSON.stringify(payload), { status: 200, headers: { 'content-type': 'application/json' } }),
    )
    startLaneAddonMenu()
    await vi.waitFor(() => {
      expect(resourceCache.observe('runtime:lane-addons').value).toMatchObject({
        kind: 'failed',
        error: { message: expect.stringContaining('unexpected') },
      })
    })
  })
})
