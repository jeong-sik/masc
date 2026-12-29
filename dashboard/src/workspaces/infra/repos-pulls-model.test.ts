import { describe, expect, it } from 'vitest'
import {
  filterPulls,
  pullReaderSentence,
  summarizePulls,
  type PullFilter,
  type RepoPull,
} from './repos-pulls-model'

describe('workspaces/infra repos-pulls-model', () => {
  it('names the token file check the server failed, and the fix for each', () => {
    expect(pullReaderSentence({ kind: 'token_unreadable', error: 'not_private' })).toContain('600')
    expect(pullReaderSentence({ kind: 'token_unreadable', error: 'missing' })).toBe('GitHub 토큰 파일을 읽지 못했습니다: 파일이 없습니다.')
    expect(pullReaderSentence({ kind: 'not_declared' })).toContain('github_token_file')
    expect(pullReaderSentence({ kind: 'ready' })).toBeNull()
  })

  it('summarizes what needs a hand', () => {
    const pulls: RepoPull[] = [
      { number: 1, draft: false, checks: 'passing', review: 'approved', mergeable: 'mergeable', headReview: 'reviewed_on_head', headApproved: true, author: 'a', keeper: null, title: 't' },
      { number: 2, draft: true, checks: 'passing', review: 'approved', mergeable: 'mergeable', headReview: 'reviewed_on_head', headApproved: true, author: 'a', keeper: null, title: 't' },
      { number: 3, draft: false, checks: 'failing', review: 'changes_requested', mergeable: 'conflicting', headReview: 'unknown', headApproved: null, author: null, keeper: null, title: null },
    ]
    expect(summarizePulls(pulls)).toEqual({ total: 3, conflicting: 1, checksFailing: 1, changesRequested: 1, ready: 1 })
  })

  it('does not count an approval of an earlier commit as ready to merge', () => {
    const approved = (number: number, headReview: RepoPull['headReview'], headApproved: boolean | null): RepoPull => (
      { number, draft: false, checks: 'passing', review: 'approved', mergeable: 'mergeable', headReview, headApproved, author: 'a', keeper: null, title: 't' }
    )
    const pulls = [
      approved(1, 'reviewed_on_head', true),
      approved(2, 'not_reviewed_on_head', false),
      approved(3, 'review_history_incomplete', null),
      approved(4, 'unknown', null),
      approved(5, 'reviewed_on_head', false),
      approved(6, 'reviewed_on_head', null),
    ]
    expect(summarizePulls(pulls).ready).toBe(1)
    expect(filterPulls(pulls, 'ready').map((pull) => pull.number)).toEqual([1])
  })

  it('narrows the table to the rows a chip counts', () => {
    const pulls: RepoPull[] = [
      { number: 1, draft: false, checks: 'passing', review: 'approved', mergeable: 'mergeable', headReview: 'reviewed_on_head', headApproved: true, author: 'a', keeper: null, title: 't' },
      { number: 2, draft: false, checks: 'failing', review: 'waiting', mergeable: 'mergeable', headReview: 'unknown', headApproved: null, author: 'a', keeper: null, title: 't' },
      { number: 3, draft: false, checks: 'passing', review: 'changes_requested', mergeable: 'conflicting', headReview: 'unknown', headApproved: null, author: 'a', keeper: null, title: 't' },
    ]
    const numbers = (filter: PullFilter) => filterPulls(pulls, filter).map((pull) => pull.number)
    expect(numbers('all')).toEqual([1, 2, 3])
    expect(numbers('ready')).toEqual([1])
    expect(numbers('checksFailing')).toEqual([2])
    expect(numbers('conflicting')).toEqual([3])
    expect(numbers('changesRequested')).toEqual([3])
  })
})
