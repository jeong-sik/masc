import { describe, expect, it } from 'vitest'
import { moduleAddrKey } from '../../lib/patchbay-address'
import { DOMAIN_SOURCES, type PatchbayCable } from '../../patchbay/patchbay-model'
import { defaultRackMode, onShelf, rackScopeOf, unusedOnShelf } from './patchbay-rack-scope'

function cable(id: string, fromJack: string, toJack: string): Pick<PatchbayCable, 'id' | 'fromJack' | 'toJack'> {
  return { id, fromJack, toJack }
}

// The shape of 「WKBL 넘겨주기」: one domain port wired to three Keepers.
const HANDOFF = [
  cable('c1', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-data.in.inbox'),
  cable('c2', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-front.in.inbox'),
  cable('c3', 'domain:verifier.out.verdict_approved', 'keeper:wkbl-web-leader.in.inbox'),
]

describe('rackScopeOf', () => {
  it('names the one domain source and the three Keepers of a three-cable handoff, nothing else', () => {
    expect([...rackScopeOf(HANDOFF)].sort()).toEqual([
      'domain:verifier',
      'keeper:wkbl-data',
      'keeper:wkbl-front',
      'keeper:wkbl-web-leader',
    ])
  })

  it('names nothing for a patch with no cable', () => {
    expect(rackScopeOf([]).size).toBe(0)
  })

  it('names the Add-on a cable reaches', () => {
    const scope = rackScopeOf([cable('c1', 'tool:masc_transition.out.succeeded', 'addon:run1/wkbl.in.refresh')])
    expect(scope.has(moduleAddrKey({ kind: 'addon', runId: 'run1', installationId: 'wkbl' }))).toBe(true)
    expect(scope.has(moduleAddrKey({ kind: 'tool', name: 'masc_transition' }))).toBe(true)
    expect(scope.size).toBe(2)
  })

  it('skips a jack it cannot read instead of naming a module for it', () => {
    expect(rackScopeOf([cable('c1', 'not-a-jack', 'keeper:a.in.inbox')])).toEqual(new Set(['keeper:a']))
  })
})

describe('onShelf', () => {
  const scope = rackScopeOf(HANDOFF)
  const keepers = ['wkbl-data', 'wkbl-front', 'wkbl-web-leader', 'music-studio', 'reviewer']
  const keeperKey = (name: string) => moduleAddrKey({ kind: 'keeper', name })

  it('keeps only the modules the cables name in 보기', () => {
    expect(onShelf('view', scope, keepers, keeperKey)).toEqual(['wkbl-data', 'wkbl-front', 'wkbl-web-leader'])
    const sources = onShelf('view', scope, DOMAIN_SOURCES, (d) => moduleAddrKey({ kind: 'domain', source: d.source }))
    expect(sources.map((d) => d.source)).toEqual(['verifier'])
  })

  it('keeps every module in 편집', () => {
    expect(onShelf('edit', scope, keepers, keeperKey)).toEqual(keepers)
  })

  it('keeps nothing in 보기 for a patch with no cable', () => {
    expect(onShelf('view', rackScopeOf([]), keepers, keeperKey)).toEqual([])
  })
})

describe('unusedOnShelf', () => {
  const scope = rackScopeOf(HANDOFF)

  it('marks a card no cable names in 편집 only', () => {
    expect(unusedOnShelf('edit', scope, ['keeper:music-studio'])).toBe(true)
    expect(unusedOnShelf('edit', scope, ['keeper:music-studio', 'keeper:wkbl-data'])).toBe(false)
    expect(unusedOnShelf('view', scope, ['keeper:music-studio'])).toBe(false)
  })

  it('marks nothing while the patch has no cable', () => {
    expect(unusedOnShelf('edit', rackScopeOf([]), ['keeper:music-studio'])).toBe(false)
  })
})

describe('defaultRackMode', () => {
  const saved = { isNew: false, sandbox: false, cableCount: 3, unsaved: false }

  it('opens a saved patch with a cable in 보기', () => {
    expect(defaultRackMode(saved)).toBe('view')
  })

  it('opens in 편집 a new patch, a preset preview or walkthrough, a patch with no cable, and a patch with unsaved edits', () => {
    expect(defaultRackMode({ ...saved, isNew: true })).toBe('edit')
    expect(defaultRackMode({ ...saved, sandbox: true })).toBe('edit')
    expect(defaultRackMode({ ...saved, cableCount: 0 })).toBe('edit')
    expect(defaultRackMode({ ...saved, unsaved: true })).toBe('edit')
  })
})
