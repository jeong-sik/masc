import { describe, expect, it } from 'vitest'
import { filterPulls, pullReaderSentence, summarizePulls, type PullFilter, type PullStates } from './repos-pulls-model'

const pull = (number: number, over: Partial<PullStates> = {}): PullStates & { readonly number: number } => ({
  number,
  draft: false,
  checks: 'PASSING',
  review: 'APPROVED',
  mergeable: 'MERGEABLE',
  headReview: 'REVIEWED_ON_HEAD',
  headApproved: true,
  ...over,
})

describe('workspaces/infra repos-pulls-model', () => {
  it('names the token file check the server failed, and the fix for each', () => {
    expect(pullReaderSentence({ __typename: 'PullsReaderTokenUnreadable', error: 'NOT_PRIVATE' })).toContain('600')
    expect(pullReaderSentence({ __typename: 'PullsReaderTokenUnreadable', error: 'MISSING' }))
      .toBe('GitHub 토큰 파일을 읽지 못했습니다: 파일이 없습니다.')
    expect(pullReaderSentence({ __typename: 'PullsReaderNotDeclared' })).toContain('github_token_file')
    expect(pullReaderSentence({ __typename: 'PullsReaderReady' })).toBeNull()
  })

  it('counts what needs a hand, and narrows the table to the rows a chip counts', () => {
    const pulls = [
      pull(1),
      pull(2, { draft: true }),
      pull(3, { checks: 'FAILING', review: 'WAITING' }),
      pull(4, { review: 'CHANGES_REQUESTED', mergeable: 'CONFLICTING' }),
    ]
    expect(summarizePulls(pulls)).toEqual({ total: 4, conflicting: 1, checksFailing: 1, changesRequested: 1, ready: 1 })
    const numbers = (filter: PullFilter) => filterPulls(pulls, filter).map((row) => row.number)
    expect(numbers('all')).toEqual([1, 2, 3, 4])
    expect(numbers('ready')).toEqual([1])
    expect(numbers('checksFailing')).toEqual([3])
    expect(numbers('conflicting')).toEqual([4])
    expect(numbers('changesRequested')).toEqual([4])
  })

  it('does not count an approval of an earlier commit as ready to merge', () => {
    const pulls = [
      pull(1),
      pull(2, { headReview: 'NOT_REVIEWED_ON_HEAD', headApproved: false }),
      pull(3, { headReview: 'REVIEW_HISTORY_INCOMPLETE', headApproved: null }),
      pull(4, { headReview: 'UNKNOWN', headApproved: null }),
      pull(5, { headApproved: false }),
      pull(6, { headApproved: null }),
    ]
    expect(filterPulls(pulls, 'ready').map((row) => row.number)).toEqual([1])
  })
})
