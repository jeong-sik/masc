import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { keeperToolApprovalsData } from '../test-support/keeper-tool-approvals'
import { readKeeperToolApprovals } from './keeper-tool-approvals'

function graphqlAnswer(body: unknown): { fetchImpl: typeof fetch; urls: string[] } {
  const urls: string[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL) => {
    urls.push(String(input))
    return new Response(JSON.stringify(body), { status: 200, headers: { 'content-type': 'application/json' } })
  })
  return { fetchImpl: fetchImpl as unknown as typeof fetch, urls }
}

beforeEach(() => {
  resetRelayEnvironmentForTest()
})

afterEach(() => {
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
})

describe('readKeeperToolApprovals', () => {
  it('asks Query.keeperToolApprovals by its operation name', async () => {
    const { fetchImpl, urls } = graphqlAnswer({ data: keeperToolApprovalsData([]) })
    const res = await readKeeperToolApprovals({ fetchImpl })
    expect(res.ok).toBe(true)
    expect(urls).toHaveLength(1)
    expect(urls[0]).toContain('/graphql')
    expect(urls[0]).toContain('operationName=KeeperToolApprovalsQuery')
  })

  it('keeps every field of a wait and derives the revision from its id and time', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: keeperToolApprovalsData([
        {
          approvalId: 'ap-7',
          toolCallId: 'tc-7',
          keeperName: 'code-reviewer',
          tool: 'masc_git_push',
          args: '{"remote":"origin"}',
          question: 'Allow push?',
          because: '  Protected branch  ',
          askedAt: 1700000100.5,
          timeoutSec: 120,
          pushedToOperator: true,
          viewerCanAnswer: false,
        },
      ]),
    })
    const res = await readKeeperToolApprovals({ fetchImpl })
    if (!res.ok) throw new Error(res.error.message)
    expect(res.value).toEqual([
      {
        approvalId: 'ap-7',
        toolCallId: 'tc-7',
        keeper: 'code-reviewer',
        tool: 'masc_git_push',
        args: '{"remote":"origin"}',
        question: 'Allow push?',
        because: 'Protected branch',
        askedAt: 1700000100.5,
        timeoutSec: 120,
        revision: 'ap-7:1700000100.5',
        pushedToOperator: true,
        viewerCanAnswer: false,
      },
    ])
  })

  it('gives two waits with the same id but another time two revisions', async () => {
    const first = graphqlAnswer({ data: keeperToolApprovalsData([{ approvalId: 'ap-1', askedAt: 10 }]) })
    const second = graphqlAnswer({ data: keeperToolApprovalsData([{ approvalId: 'ap-1', askedAt: 20 }]) })
    const a = await readKeeperToolApprovals({ fetchImpl: first.fetchImpl })
    const b = await readKeeperToolApprovals({ fetchImpl: second.fetchImpl })
    if (!a.ok || !b.ok) throw new Error('reads failed')
    expect(a.value[0]?.revision).not.toBe(b.value[0]?.revision)
  })

  it.each([
    ['no list', { data: {} }],
    ['a null list', { data: { keeperToolApprovals: null } }],
    ['another field', { data: { approvals: [] } }],
  ])('fails instead of listing nothing when the answer has %s', async (_label, body) => {
    const { fetchImpl } = graphqlAnswer(body)
    const res = await readKeeperToolApprovals({ fetchImpl })
    expect(res.ok).toBe(false)
  })

  it('returns the server error instead of an empty list when the read is refused', async () => {
    const { fetchImpl } = graphqlAnswer({
      data: null,
      errors: [{ message: 'Keeper read judge is not configured' }],
    })
    const res = await readKeeperToolApprovals({ fetchImpl })
    expect(res.ok).toBe(false)
    if (res.ok) return
    expect(res.error.message).toContain('Keeper read judge is not configured')
  })
})
