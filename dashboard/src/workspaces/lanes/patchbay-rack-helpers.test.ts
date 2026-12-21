import { describe, expect, it } from 'vitest'
import { inJack, moduleAddrKey, outJack } from './patchbay-address'
import {
  extractQuorumPorts,
  filterBayPorts,
  formatSlugTitle,
  isParsedFilterKind,
  isParsedGateKind,
  mergeGroupAndRoleProgress,
  moveKeeperBetweenGroups,
  pendingMoveQuestion,
  storageFailureMessage,
  type BayPort,
} from './patchbay-rack-helpers'
import type { PatchbayCable, PatchbayGroup } from './patchbay-model'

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
  it('formats storage failures and slug titles consistently', () => {
    expect(storageFailureMessage('ENOSPC')).toBe('서버 디스크 오류로 바뀐 것이 없습니다: ENOSPC')
    expect(formatSlugTitle('fe-qa_review')).toBe('FE QA Review')
  })

  it('builds distinct confirmation questions per PendingMove kind', () => {
    expect(pendingMoveQuestion({ kind: 'revert' }, 'MyPatch')).toContain('되돌리시겠습니까')
    expect(pendingMoveQuestion({ kind: 'open', patchId: 'p2' }, 'MyPatch')).toContain('다른 패치')
  })

  it('extracts sorted unique quorum ports including preferredK', () => {
    const src = outJack(moduleAddrKey({ kind: 'domain', source: 'tasks' }), 'task_created')
    const reviewers = moduleAddrKey({ kind: 'group', id: 'reviewers' })
    const other = moduleAddrKey({ kind: 'group', id: 'other' })
    const cables = [
      cable(src, inJack(reviewers, 'quorum:3')),
      cable(src, inJack(reviewers, 'quorum:2')),
      cable(src, inJack(other, 'quorum:5')),
    ]
    expect(extractQuorumPorts('reviewers', cables, 1)).toEqual([1, 2, 3])
  })

  it('moves keepers across groups while keeping single-group membership', () => {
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

  it('filters bay ports by wiring, armed compatibility, and pinned jack', () => {
    const ports: BayPort[] = [
      { jack: 'g.in:a', label: 'A', tone: 'blue', wired: false, dir: 'in' },
      { jack: 'g.in:b', label: 'B', tone: 'blue', wired: true, dir: 'in' },
      { jack: 'g.in:c', label: 'C', tone: 'blue', wired: false, dir: 'in' },
    ]
    const folded = filterBayPorts(ports, false, 'src.out:x', (j) => j === 'g.in:c', false)
    expect(folded.visible.map((p) => p.jack)).toEqual(['g.in:b', 'g.in:c'])
    expect(folded.hiddenCount).toBe(1)
  })

  it('validates gate and filter kind guards strictly', () => {
    expect(isParsedGateKind('group_has_idle')).toBe(true)
    expect(isParsedGateKind('bogus')).toBe(false)
    expect(isParsedFilterKind('has_ref_task')).toBe(true)
    expect(isParsedFilterKind('bogus')).toBe(false)
  })
})
