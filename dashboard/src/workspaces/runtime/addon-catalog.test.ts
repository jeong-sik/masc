import { describe, expect, it } from 'vitest'
import { ok, err } from '../../lib/result'
import {
  groupCatalogPackages,
  isBrowserAddonSelection,
  scopeAsksForModule,
  visibleMachineStreamSources,
} from './addon-catalog'
import { machineStreamSources } from './machine-spectator'
import type { RackWiring } from './addon-rack'
import type { LaneAddonAskRow } from './types'

function makeWiring(browserService: boolean): RackWiring {
  return {
    inputs: [],
    records: [],
    outputs: [],
    exportedTools: [],
    contributions: ['observe'],
    exactOutputs: [],
    refreshPolicy: 'every_hint',
    visibility: { kind: 'shared' },
    hostSampling: false,
    webSearch: false,
    browserService,
  }
}

function makeAsk(declarationId: string, askId: string): LaneAddonAskRow {
  return {
    declaration_id: declarationId,
    ask_id: askId,
    title: `Ask ${askId}`,
    asked_at: 1_700_000_000,
    context: null,
    questions: [{ id: 'q1', prompt: 'Continue?' }],
    resolution: { state: 'open' },
  }
}

describe('groupCatalogPackages', () => {
  it('keeps single-revision packages flat with empty older lists in server order', () => {
    const entries = [
      { id: 'alpha', revision: '1.0.0', manifest_path: '/p/alpha/lane.toml' },
      { id: 'beta', revision: '0.2.0', manifest_path: '/p/beta/lane.toml' },
    ]
    expect(groupCatalogPackages(entries)).toEqual([
      { id: 'alpha', primary: entries[0], older: [] },
      { id: 'beta', primary: entries[1], older: [] },
    ])
  })

  it('folds additional revisions under the first-seen entry for each package id', () => {
    const a1 = { id: 'alpha', revision: '2.0.0', manifest_path: '/p/alpha-2/lane.toml' }
    const b1 = { id: 'beta', revision: '1.0.0', manifest_path: '/p/beta/lane.toml' }
    const a2 = { id: 'alpha', revision: '1.5.0', manifest_path: '/p/alpha-15/lane.toml' }
    const a3 = { id: 'alpha', revision: '1.0.0', manifest_path: '/p/alpha-1/lane.toml' }
    expect(groupCatalogPackages([a1, b1, a2, a3])).toEqual([
      { id: 'alpha', primary: a1, older: [a2, a3] },
      { id: 'beta', primary: b1, older: [] },
    ])
  })

  it('returns empty array for empty catalog', () => {
    expect(groupCatalogPackages([])).toEqual([])
  })
})

describe('isBrowserAddonSelection', () => {
  it('recognizes uiCategory browser, wiring browserService, package.service browser, and browser addon_id', () => {
    expect(isBrowserAddonSelection({ uiCategory: 'browser', wiring: null }, null)).toBe(true)
    expect(isBrowserAddonSelection({ uiCategory: 'analysis', wiring: ok(makeWiring(true)) }, null)).toBe(true)
    expect(isBrowserAddonSelection(null, { addon_id: 'custom', package: { service: 'browser' } })).toBe(true)
    expect(isBrowserAddonSelection(null, { addon_id: 'browser-ego' })).toBe(true)
    expect(isBrowserAddonSelection(null, { addon_id: 'browser' })).toBe(true)
  })

  it('returns false for non-browser modules and empty selections', () => {
    expect(isBrowserAddonSelection(null, null)).toBe(false)
    expect(isBrowserAddonSelection({ uiCategory: 'execution_environment', wiring: ok(makeWiring(false)) }, { addon_id: 'msx-machine' })).toBe(false)
    expect(isBrowserAddonSelection({ uiCategory: 'analysis', wiring: err('bad wiring') }, { addon_id: 'fusion-report' })).toBe(false)
  })
})

describe('scopeAsksForModule', () => {
  const asks = [makeAsk('decl-a', 'ask-1'), makeAsk('decl-b', 'ask-2'), makeAsk('decl-a', 'ask-3')]

  it('returns all asks when installationId is null (whole-rack or undeclared)', () => {
    expect(scopeAsksForModule(asks, null)).toEqual({ visible: asks, otherCount: 0 })
  })

  it('filters asks to the selected declaration_id and counts other modules asks', () => {
    const scoped = scopeAsksForModule(asks, 'decl-a')
    expect(scoped.visible.map((a) => a.ask_id)).toEqual(['ask-1', 'ask-3'])
    expect(scoped.otherCount).toBe(1)

    const none = scopeAsksForModule(asks, 'decl-c')
    expect(none.visible).toEqual([])
    expect(none.otherCount).toBe(3)
  })
})

describe('visibleMachineStreamSources', () => {
  const [dos, msx] = machineStreamSources

  it('shows all sources in whole-rack mode', () => {
    expect(visibleMachineStreamSources(false, machineStreamSources, undefined, null)).toEqual(machineStreamSources)
  })

  it('scopes to the selected machine source, keeping an open spectator labeled when different', () => {
    expect(visibleMachineStreamSources(true, machineStreamSources, msx, null)).toEqual([msx])
    expect(visibleMachineStreamSources(true, machineStreamSources, msx, msx)).toEqual([msx])
    expect(visibleMachineStreamSources(true, machineStreamSources, msx, dos)).toEqual([msx, dos])
    expect(visibleMachineStreamSources(true, machineStreamSources, undefined, dos)).toEqual([dos])
    expect(visibleMachineStreamSources(true, machineStreamSources, undefined, null)).toEqual([])
  })
})
