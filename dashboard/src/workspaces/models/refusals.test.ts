import { expect, it } from 'vitest'
import { readRefusals } from './refusals'
import { fusionWords } from './words'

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

it('tells a seat of Fusion by its preset, whatever that is called, and leaves one it does not know as the server names it', () => {
  const { ko } = fusionWords(['my.trio.panel', 'my.trio.judge', 'duo.referee'])
  expect([ko.split('「my.trio」').length, ko.includes('my.trio.'), ko.includes('duo.referee')]).toEqual([2, false, true])
})
