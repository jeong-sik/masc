import { describe, expect, it } from 'vitest'
import {
  hiddenIn,
  moduleListItems,
  parseHiddenModules,
  serializeHiddenModules,
  shownScope,
  withModuleHidden,
  withOnlyWired,
  withoutPatch,
} from './patchbay-hidden-modules'

describe('the modules a reader hid from a patch in 보기', () => {
  const handoffWired = new Set(['domain:verifier', 'keeper:wkbl-front', 'keeper:wkbl-data'])

  it('keeps each patch its own list and drops a patch once nothing in it is hidden', () => {
    const one = withModuleHidden(new Map(), 'handoff', handoffWired, 'keeper:wkbl-front', true)
    const two = withModuleHidden(one, 'review', new Set(['group:reviewers']), 'group:reviewers', true)
    expect(two).toEqual(new Map([['handoff', ['keeper:wkbl-front']], ['review', ['group:reviewers']]]))
    expect([...hiddenIn(two, 'handoff')]).toEqual(['keeper:wkbl-front'])
    expect(hiddenIn(two, 'other').size).toBe(0)

    expect(withModuleHidden(two, 'handoff', handoffWired, 'keeper:wkbl-front', false))
      .toEqual(new Map([['review', ['group:reviewers']]]))
    expect(withoutPatch(two, 'review')).toEqual(new Map([['handoff', ['keeper:wkbl-front']]]))
  })

  it('answers for a patch whose id every object already has as a name', () => {
    for (const id of ['constructor', '__proto__', 'toString']) {
      expect(hiddenIn(new Map(), id).size).toBe(0)
      const hidden = withModuleHidden(new Map(), id, handoffWired, 'keeper:wkbl-data', true)
      expect([...hiddenIn(parseHiddenModules(serializeHiddenModules(hidden)), id)]).toEqual(['keeper:wkbl-data'])
    }
  })

  it('forgets a hidden module the patch no longer wires, so wiring it again draws it', () => {
    const stale = new Map([['handoff', ['keeper:gone', 'keeper:wkbl-data']]])
    expect(withOnlyWired(stale, 'handoff', handoffWired)).toEqual(new Map([['handoff', ['keeper:wkbl-data']]]))
    expect(withOnlyWired(stale, 'handoff', new Set(['domain:verifier']))).toEqual(new Map())
    const kept = new Map([['handoff', ['keeper:wkbl-data']]])
    expect(withOnlyWired(kept, 'handoff', handoffWired)).toBe(kept)
    // Hiding one more module drops the stale key on the way.
    expect(withModuleHidden(stale, 'handoff', handoffWired, 'keeper:wkbl-front', true))
      .toEqual(new Map([['handoff', ['keeper:wkbl-data', 'keeper:wkbl-front']]]))
  })

  it('reads back only lists of module keys, so a damaged entry hides nothing', () => {
    expect(parseHiddenModules(JSON.stringify({ handoff: ['keeper:a', 3, null], bad: 'keeper:b', empty: [] })))
      .toEqual(new Map([['handoff', ['keeper:a']]]))
    expect(parseHiddenModules('["keeper:a"]')).toEqual(new Map())
    expect(parseHiddenModules('null')).toEqual(new Map())
  })

  it('takes hidden modules out of the cables’ ends and leaves the rest', () => {
    const wired = new Set(['domain:verifier', 'keeper:a', 'keeper:b'])
    expect([...shownScope(wired, new Set(['keeper:b', 'keeper:gone']))]).toEqual(['domain:verifier', 'keeper:a'])
    expect(shownScope(wired, new Set())).toBe(wired)
  })

  it('names each module by kind and name, in the order the shelves draw them', () => {
    const wired = new Set([
      'keeper:wkbl-data',
      'group:reviewers',
      'domain:verifier',
      'utility:join-wide',
      'addon:run1/wkbl',
      'tool:masc_lane_act',
    ])
    expect(moduleListItems(wired, new Map([['reviewers', '리뷰']])).map((item) => item.label)).toEqual([
      '기본 이벤트 · 검증',
      '도구 · masc_lane_act',
      'Add-on · wkbl (run1)',
      '논리 제어 · join-wide',
      '그룹 · 리뷰',
      'Keeper · wkbl-data',
    ])
  })
})
