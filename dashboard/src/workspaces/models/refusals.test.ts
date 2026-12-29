import { expect, it } from 'vitest'
import { readRefusals } from './refusals'

it('reads what a job waits for and which of its models cannot do it, and gives the words of the server for a code it does not know', () => {
  const refusals = [
    { code: 'count_missing', account: 'claude-work', job: 'hitl_auto_judge' },
    { code: 'limit_missing', job: 'librarian_memory' },
    { code: 'cannot_judge', job: 'verifier_exact', step: 1, service: 'codex', model: 'sol', detail: 'why' },
  ]
  expect(readRefusals({ refusals }, 'all of it')).toEqual([
    { code: 'count_missing', account: 'claude-work', place: { kind: 'job', name: 'hitl_auto_judge', step: null } },
    { code: 'limit_missing', job: 'librarian_memory' },
    { code: 'cannot_judge', place: { kind: 'job', name: 'verifier_exact', step: 1 } },
  ])
  expect(readRefusals({ refusals: [{ code: 'something_new', job: 'verifier_exact' }] }, 'all of it')).toEqual([{ code: 'unreadable', message: 'all of it' }])
})

it('reads the assignments that prevented an order removal and rejects an incomplete answer', () => {
  const refusal = { code: 'order_in_use', order: 'review', keepers: ['reader'], decisions: ['[system_one.routes].context_review'], default: false, spare: true }
  const refusals = [refusal, { ...refusal, spare: null }]
  expect(readRefusals({ refusals }, 'could not remove the order')).toEqual([
    { code: 'order_in_use', order: 'review', keepers: ['reader'], decisions: ['[system_one.routes].context_review'], isDefault: false, isSpare: true },
    { code: 'unreadable', message: 'could not remove the order' },
  ])
})
