// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resourceCache, sessionEpoch } from '../core'
import { laneAddonsRelayData } from '../test-support/lane-addons-graphql'
import { fetchLaneAddonsRelay } from '../workspaces/runtime/lane-addons-relay'
import {
  LANE_ADDONS_CACHE_KEY,
  type LaneAddonConfiguration,
  type LaneAddonDeclaration,
} from '../workspaces/runtime/types'
import {
  LANE_ADDON_CATEGORIES,
  groupLaneAddonMenuEntries,
  laneAddonMenu,
  laneAddonMenuEntries,
} from './lane-addon-menu'

const declaration = (overrides: Partial<LaneAddonDeclaration>): LaneAddonDeclaration => ({
  id: 'decl',
  source_path: '/x/lane.toml',
  enabled: true,
  instance_id: 'inst',
  source_revision: 'src', desired_revision: 'rev',
  title: 'Add-on',
  ui_category: null,
  application: { kind: 'applied', instance_id: 'inst' },
  ...overrides,
})

const configuration = (declarations: readonly LaneAddonDeclaration[]): LaneAddonConfiguration => ({
  directory: '/x',
  complete: true,
  issues: [],
  declarations,
})

describe('laneAddonMenuEntries', () => {
  it('reads declarations with the installation id, live instance and category', () => {
    const entries = laneAddonMenuEntries(configuration([
      declaration({ id: 'memory', instance_id: 'worker-1', ui_category: 'memory_judgment', title: 'Librarian' }),
      declaration({ id: 'studio', instance_id: null, ui_category: 'voice_media', title: 'Music Studio' }),
    ]), new Set(['worker-1']))
    expect(entries).toEqual([
      { installationId: 'memory', instanceId: 'worker-1', title: 'Librarian', uiCategory: 'memory_judgment', enabled: true, live: true },
      { installationId: 'studio', instanceId: null, title: 'Music Studio', uiCategory: 'voice_media', enabled: true, live: false },
    ])
  })

  it('treats an unknown or missing category as uncategorized and never guesses from the id', () => {
    const entries = laneAddonMenuEntries(configuration([
      declaration({ id: 'browser-lane', ui_category: 'Browser' }),
      declaration({ id: 'memory_judgment' }),
    ]))
    expect(entries.map((e) => e.uiCategory)).toEqual(['uncategorized', 'uncategorized'])
  })

  it('shows the declaration id for a missing or blank title and lists nothing for a null configuration', () => {
    expect(laneAddonMenuEntries(null)).toEqual([])
    const entries = laneAddonMenuEntries(configuration([
      declaration({ id: 'quiz', title: null }),
      declaration({ id: 'blank', title: ' ' }),
    ]))
    expect(entries.map((e) => e.title)).toEqual(['quiz', 'blank'])
  })
})

describe('groupLaneAddonMenuEntries', () => {
  it('groups in the server category order with the uncategorized tail and omits empty groups', () => {
    const groups = groupLaneAddonMenuEntries(
      laneAddonMenuEntries(configuration([
        declaration({ id: 'a', ui_category: 'analysis', title: 'A' }),
        declaration({ id: 'b', title: 'B' }),
        declaration({ id: 'c', ui_category: 'browser', title: 'C' }),
        declaration({ id: 'd', ui_category: 'analysis', title: 'D' }),
      ])),
    )
    expect(groups.map((g) => g.category)).toEqual(['browser', 'analysis', 'uncategorized'])
    expect(groups.find((g) => g.category === 'analysis')?.entries.map((e) => e.installationId)).toEqual(['a', 'd'])
    expect(groups.find((g) => g.category === 'uncategorized')?.label).toBe('기타')
    expect(groups[0]?.label).toBe('브라우저')
    expect(LANE_ADDON_CATEGORIES).toHaveLength(6)
  })
})

describe('laneAddonMenu', () => {
  const json = (body: unknown) =>
    new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  const payload = {
    configuration: configuration([declaration({ id: 'memory', ui_category: 'memory_judgment', title: 'Librarian' })]),
    instances: [],
  }
  /** The read the Add-ons tab sends. The menu sends none of its own. */
  const readAsTheAddonsTab = () =>
    resourceCache.fetch(
      LANE_ADDONS_CACHE_KEY,
      (signal) => fetchLaneAddonsRelay({ signal, includeRetained: false }),
      { reason: 'mount' },
    )

  beforeEach(() => {
    sessionEpoch.value += 1
    resourceCache.clearAll()
  })
  afterEach(() => {
    vi.restoreAllMocks()
  })

  it('lists the groups of the Add-ons tab read and sends no request of its own', async () => {
    const spy = vi.spyOn(globalThis, 'fetch').mockResolvedValue(json(laneAddonsRelayData(payload)))
    expect(laneAddonMenu.value).toEqual([])
    expect(spy).not.toHaveBeenCalled()
    await readAsTheAddonsTab()
    expect(laneAddonMenu.value.map((g) => g.category)).toEqual(['memory_judgment'])
    expect(laneAddonMenu.value[0]?.entries[0]?.title).toBe('Librarian')
    expect(spy).toHaveBeenCalledTimes(1)
  })

  it('lists no groups once the session epoch changes', async () => {
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(json(laneAddonsRelayData(payload)))
    await readAsTheAddonsTab()
    expect(laneAddonMenu.value).toHaveLength(1)
    sessionEpoch.value += 1
    expect(laneAddonMenu.value).toEqual([])
  })

  it('lists no groups when the Add-ons tab read fails to decode', async () => {
    const refused = {
      configuration: { ...configuration([]), declarations: [{ ...declaration({}), application: { kind: 'unexpected' } }] },
      instances: [],
    }
    vi.spyOn(globalThis, 'fetch').mockResolvedValue(json(laneAddonsRelayData(refused)))
    await readAsTheAddonsTab()
    expect(resourceCache.peek(LANE_ADDONS_CACHE_KEY)?.kind).toBe('failed')
    expect(laneAddonMenu.value).toEqual([])
  })

  it('strictly rejects malformed Relay fields without silent defaults', async () => {
    const cases: { readonly name: string; readonly mutate: (data: Record<string, unknown>) => void }[] = [
      {
        name: 'APPLIED with blank instanceId',
        mutate: (data) => {
          const decl = (((data.laneAddons as Record<string, unknown>).configuration as Record<string, unknown>).declarations as Record<string, unknown>[])[0]!
          decl.application = { kind: 'APPLIED', instanceId: '  ', messages: [] }
        },
      },
      {
        name: 'unknown application kind',
        mutate: (data) => {
          const decl = (((data.laneAddons as Record<string, unknown>).configuration as Record<string, unknown>).declarations as Record<string, unknown>[])[0]!
          decl.application = { kind: 'PAUSED', instanceId: null, messages: [] }
        },
      },
      {
        name: 'non-record packageJson',
        mutate: (data) => {
          const decl = (((data.laneAddons as Record<string, unknown>).configuration as Record<string, unknown>).declarations as Record<string, unknown>[])[0]!
          decl.packageJson = '[]'
        },
      },
      {
        name: 'non-record non-null fieldsJson',
        mutate: (data) => {
          (data.laneAddons as Record<string, unknown>).rows = [{
            rowId: 'r1', laneId: 'l1', kind: 'VALUE', title: 't', observedAt: 0, subjectId: 's1',
            clock: null, actor: null, fieldsJson: '["bad"]', evidence: [], relatedIds: [],
          }]
        },
      },
      {
        name: 'unknown uiCategory',
        mutate: (data) => {
          const decl = (((data.laneAddons as Record<string, unknown>).configuration as Record<string, unknown>).declarations as Record<string, unknown>[])[0]!
          decl.uiCategory = 'FUTURE_CATEGORY'
        },
      },
      {
        name: 'unknown row kind',
        mutate: (data) => {
          (data.laneAddons as Record<string, unknown>).rows = [{
            rowId: 'r1', laneId: 'l1', kind: 'FUTURE_KIND', title: 't', observedAt: 0, subjectId: 's1',
            clock: null, actor: null, fieldsJson: '{}', evidence: [], relatedIds: [],
          }]
        },
      },
    ]
    for (const tc of cases) {
      const body = laneAddonsRelayData(payload) as { data: Record<string, unknown> }
      tc.mutate(body.data)
      vi.spyOn(globalThis, 'fetch').mockResolvedValueOnce(json(body))
      const res = await fetchLaneAddonsRelay({ includeRetained: false })
      expect(res.ok, tc.name).toBe(false)
      if (!res.ok) expect(res.error.kind, tc.name).toBe('decode')
    }
  })
})
