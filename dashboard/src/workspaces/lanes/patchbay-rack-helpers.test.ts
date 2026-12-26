import { describe, expect, it } from 'vitest'
import { inJack, moduleAddrKey, outJack } from '../../lib/patchbay-address'
import {
  extractQuorumPorts,
  filterBayPorts,
  formatSlugTitle,
  isParsedFilterKind,
  mergeGroupAndRoleProgress,
  moveKeeperBetweenGroups,
  pendingMoveQuestion,
  storageFailureMessage,
  type BayPort,
} from './patchbay-rack-helpers'
import { createEmptyPatch, type PatchbayCable, type PatchbayGroup, type PatchbayTemplate } from '../../patchbay/patchbay-model'

function cable(fromJack: string, toJack: string): PatchbayCable {
  return {
    id: `${fromJack}->${toJack}`,
    fromJack,
    toJack,
    wake: 'NOW',
    whenFilter: 'true',
    excludeActor: false,
    gate: null,
  }
}

function group(id: string, name: string, members: PatchbayGroup['members']): PatchbayGroup {
  return {
    id,
    name,
    description: '',
    instructions: '',
    goals: [],
    requiredIdentities: [],
    members,
    outJacks: [],
    checks: [],
    checkRuns: null,
  }
}

describe('patchbay-rack-helpers', () => {
  it('includes the underlying failure reason in storageFailureMessage and title-cases slugs', () => {
    expect(storageFailureMessage('ENOSPC')).toContain('ENOSPC')
    expect(formatSlugTitle('fe-qa_review')).toBe('FE QA Review')
  })

  it('identifies the draft to reload by id and names the current patch before a move', () => {
    const emptyPatch = createEmptyPatch('demo', 'MyPatch')
    const template: PatchbayTemplate = {
      templateId: 'tpl-1',
      patch: emptyPatch,
      groups: [],
      card: null,
    }
    const reload = pendingMoveQuestion({ kind: 'revert' }, emptyPatch)
    expect(reload).toContain(emptyPatch.id)
    const questions = [
      pendingMoveQuestion({ kind: 'open', patchId: 'p2' }, emptyPatch),
      pendingMoveQuestion({ kind: 'new', patch: emptyPatch }, emptyPatch),
      pendingMoveQuestion({ kind: 'template', template }, emptyPatch),
    ]
    for (const q of questions) expect(q).toContain(emptyPatch.name)
    expect(new Set([reload, ...questions]).size).toBe(4)
  })

  it('extracts sorted unique quorum ports and clamps non-positive preferredK to 1', () => {
    const src = outJack(moduleAddrKey({ kind: 'domain', source: 'tasks' }), 'task_created')
    const reviewers = moduleAddrKey({ kind: 'group', id: 'reviewers' })
    const other = moduleAddrKey({ kind: 'group', id: 'other' })
    const cables = [
      cable(src, inJack(reviewers, 'quorum:3')),
      cable(src, inJack(reviewers, 'quorum:2')),
      cable(src, inJack(reviewers, 'quorum:3')),
      cable(src, inJack(other, 'quorum:5')),
    ]
    expect(extractQuorumPorts('reviewers', cables, 0)).toEqual([1, 2, 3])
  })

  it('moves keepers across groups while preserving single-group membership', () => {
    const groups: PatchbayGroup[] = [
      group('g1', 'G1', [{ name: 'alice', status: 'BUSY' }]),
      group('g2', 'G2', []),
    ]
    const moved = moveKeeperBetweenGroups(groups, 'alice', 'g2')
    expect(moved.find((g) => g.id === 'g1')?.members).toEqual([])
    expect(moved.find((g) => g.id === 'g2')?.members).toEqual([{ name: 'alice', status: 'BUSY' }])

    const removed = moveKeeperBetweenGroups(moved, 'alice', null)
    expect(removed.find((g) => g.id === 'g2')?.members).toEqual([])

    const merged = mergeGroupAndRoleProgress(removed, [], [{ keeperName: 'bob', groupId: 'g1' }])
    expect(merged.find((g) => g.id === 'g1')?.members).toEqual([{ name: 'bob', status: 'IDLE' }])
  })

  it('filters bay ports by wiring, armed compatibility, pinned jack, and fallback primary', () => {
    const grp = moduleAddrKey({ kind: 'group', id: 'reviewers' })
    const srcOut = outJack(moduleAddrKey({ kind: 'domain', source: 'tasks' }), 'task_created')
    const jA = inJack(grp, 'dispatch_one')
    const jB = inJack(grp, 'broadcast')
    const jC = inJack(grp, 'route_owner')
    const jD = inJack(grp, 'quorum:2')
    const ports: BayPort[] = [
      { jack: jA, label: 'A', tone: 'blue', wired: false, dir: 'in' },
      { jack: jB, label: 'B', tone: 'blue', wired: true, dir: 'in' },
      { jack: jC, label: 'C', tone: 'blue', wired: false, dir: 'in' },
      { jack: jD, label: 'D', tone: 'blue', wired: false, dir: 'in' },
    ]
    const folded = filterBayPorts(ports, false, srcOut, (j) => j === jC, false, jD)
    expect(folded.visible.map((p) => p.jack)).toEqual([jB, jC, jD])
    expect(folded.hiddenCount).toBe(1)

    const unwiredOnly: BayPort[] = [
      { jack: jA, label: 'A', tone: 'blue', wired: false, dir: 'in' },
      { jack: jC, label: 'C', tone: 'blue', wired: false, dir: 'in' },
    ]
    const fallback = filterBayPorts(unwiredOnly, false, null, () => false, true)
    expect(fallback.visible.map((p) => p.jack)).toEqual([jA])
    expect(fallback.hiddenCount).toBe(1)
  })

  it('validates ParsedFilterKind strictly', () => {
    expect(isParsedFilterKind('has_ref_task')).toBe(true)
    expect(isParsedFilterKind('bogus')).toBe(false)
  })
})
