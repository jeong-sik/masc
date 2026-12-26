import { describe, expect, it } from 'vitest'
import { savedApprovalChoices, type SavedRules } from './patchbay-saved-approvals'

const policy = {
  readable: true, problems: [], writers: ['guest', 'linked_person', 'bot', 'external_form'],
  effects: ['posts_elsewhere', 'writes_outside', 'runs_code', 'exports_report'],
}
const alpha = { id: 'alpha', name: '게시 승인' }
const beta = { id: 'beta', name: '게시 승인' }
const guest = { keeper: 'first', writers: ['guest'], ask: ['posts_elsewhere'] }
const saved: SavedRules = {
  read: 'loaded', hasRefusals: false,
  patches: [
    { ...alpha, enabled: true, outsideText: [
      guest, { ...guest, writers: ['guest', 'linked_person'] },
      { keeper: 'first', writers: ['bot'], ask: ['runs_code'] },
      { keeper: 'second', writers: ['guest'], ask: ['writes_outside'] },
    ] },
    { ...beta, enabled: true, outsideText: [
      { ...guest, ask: ['posts_elsewhere', 'writes_outside'] },
      { keeper: 'first', writers: ['external_form'], ask: ['exports_report'] },
    ] },
    { id: 'disabled', name: '중지', enabled: false, outsideText: [{ ...guest, ask: policy.effects }] },
  ],
}

describe('saved Patchbay approval choices', () => {
  it('retains each patch once per effect without crossing keepers or combining unrelated rows', () => {
    const read = (keeper: string, writer: string) => savedApprovalChoices(saved, policy, keeper, writer)
    expect(read('first', 'guest')).toEqual({
      selected: [
        { effect: 'posts_elsewhere', patches: [alpha, beta] },
        { effect: 'writes_outside', patches: [beta] },
      ],
      unselected: ['runs_code', 'exports_report'],
    })
    expect(read('second', 'guest')?.selected).toEqual([{ effect: 'writes_outside', patches: [alpha] }])
    expect(read('first', 'linked_person')?.selected).toEqual([{ effect: 'posts_elsewhere', patches: [alpha] }])
    expect(read('first', 'external_form')?.selected).toEqual([{ effect: 'exports_report', patches: [beta] }])
    expect(read('second', 'bot')).toEqual({ selected: [], unselected: policy.effects })
    expect(read('first', 'removed_writer')).toBeNull()
  })

  it('distinguishes a missing rule from an unread or incomplete snapshot', () => {
    const partial = { ...saved, hasRefusals: true }
    expect(savedApprovalChoices(partial, policy, 'first', 'bot')).toEqual({
      selected: [{ effect: 'runs_code', patches: [alpha] }], unselected: null,
    })
    expect(savedApprovalChoices(saved, { ...policy, problems: ['incomplete'] }, 'second', 'bot')?.unselected).toBeNull()
    expect(savedApprovalChoices(saved, { ...policy, readable: false }, 'first', 'guest')).toBeNull()
    for (const read of ['loading', 'failed'] as const) {
      expect(savedApprovalChoices({ ...saved, read }, policy, 'first', 'guest')).toBeNull()
    }
  })
})
