import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { decodeParentForks, readParentForks, type ParentForks } from '../../api/keeper-fork-parent'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import * as observer from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { h } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { ForkIntakeDetails } from '../../components/patchbay/patchbay-fork-intake'

const keeper = 'research'
const parent = 'trace-one#12'
const ticket = '9223372036854775806'
const origin: ParentForks['rows'][number] = {
  ticket, phase: 'joined', result: 'proposed', created_at: 1, claim_count: 1, last_claim_at: 2, settled_at: 4,
  joined_at: 5, observed_turns: 2, first_opening: { turn: '14', at: 45 },
}
const page: ParentForks = { keeper, turn_ref: parent, schema: 'masc.keeper-turn-forks.v1', journal: 'present',
  turn_log: 'tail', rows: [origin], next_before: ticket }

function mockReads(owner = 'OPERATOR', served = 'instance-a') {
  const reads: URL[] = []
  let instance = 'instance-a'
  let report = page
  const network = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const op = parseGraphqlRequest(input, init)
    if (op?.op === 'KeeperForkParentAccessQuery') {
      expect(op.vars).toEqual({ keeper })
      return Response.json({ data: { keepers: { observerInstanceId: instance, members: [
        { name: keeper, observation: { __typename: 'KeeperRosterReady', ownership: { kind: owner } } },
      ] } } })
    }
    const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
    reads.push(url)
    const data = url.searchParams.has('before') ? {
      ...page, next_before: null, rows: [{ ...origin, ticket: '72', first_opening: null, observed_turns: 0 }],
    } : report
    return Response.json(data, { headers: { 'x-masc-sse-instance-id': served } })
  })
  return { network, reads, restart(next: string, replacement: ParentForks) {
    instance = next
    served = next
    report = replacement
  } }
}

beforeEach(() => {
  resetAuthStateForTests()
  observer.resetObserverStateForTests()
  resetRelayEnvironmentForTest()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'admin' })
})
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  resetRelayEnvironmentForTest()
  observer.resetObserverStateForTests()
  resetAuthStateForTests()
})

describe('following a parent turn through its own Fork receipts', () => {
  it('requires the same parent, a strictly older page, and terminal evidence for intake', () => {
    for (const bad of [
      { ...page, turn_ref: 'other#12' }, { ...page, keeper: 'other' },
      { ...page, next_before: '3' }, { ...page, rows: [origin, origin] },
      { ...page, rows: [{ ...origin, receipt: 'private' }] },
      { ...page, rows: [{ ...origin, observed_turns: 0 }] },
      { ...page, turn_log: 'unavailable' },
      { ...page, rows: [{ ...origin, joined_at: null }] },
    ]) expect(() => decodeParentForks(bad, keeper, parent, null)).toThrow()
    expect(() => decodeParentForks(page, keeper, parent, ticket)).toThrow()
  })

  it('never carries a cursor across instances and allows an explicit first page before SSE', async () => {
    const { reads, restart } = mockReads()
    const ui = render(h(ForkIntakeDetails, { keeper, parent, visit: vi.fn() }))
    fireEvent.click(ui.getByRole('button', { name: /Fork 보기/ }))
    await ui.findByRole('button', { name: /research #14/ })
    restart('instance-b', { ...page, turn_log: 'unavailable', next_before: null,
      rows: [{ ...origin, first_opening: null, observed_turns: 0 }] })
    fireEvent.click(ui.getByRole('button', { name: '이전 분기 보기' }))
    await ui.findByRole('alert')
    expect(reads).toHaveLength(1)
    fireEvent.click(ui.getByRole('button', { name: '분기 새로고침' }))
    await ui.findByText(/턴 기록을 읽지 못해/)
    expect(ui.queryByRole('button', { name: /research #14/ })).toBeNull()
    expect(reads).toHaveLength(2)
    expect(reads[1]!.searchParams.has('before')).toBe(false)
    restart('instance-c', page)
    fireEvent.click(ui.getByRole('button', { name: /Fork 접기/ }))
    fireEvent.click(ui.getByRole('button', { name: /Fork 보기/ }))
    await ui.findByRole('button', { name: /research #14/ })
    expect(reads).toHaveLength(3)
  })

  it.each(['PERSON', 'UNKNOWN'])('makes no journal read for %s ownership', async owner => {
    const { reads, network } = mockReads(owner)
    const result = await readParentForks(keeper, parent, null, null, new AbortController().signal)
    expect(result).toBeNull()
    expect(network).toHaveBeenCalledOnce()
    expect(reads).toHaveLength(0)
  })

  it('does not issue either read for a Worker and refuses a different server instance', async () => {
    const { network } = mockReads('OPERATOR', 'instance-b')
    authSession.value = makeSignedInSession({ role: 'worker' })
    const open = () => readParentForks(keeper, parent, null, null, new AbortController().signal)
    expect(await open()).toBeNull()
    expect(network).not.toHaveBeenCalled()
    authSession.value = makeSignedInSession({ role: 'admin' })
    expect(await open()).toBeNull()
    expect(network).toHaveBeenCalledTimes(2)
  })

  it('reads only on demand, keeps an exact int64 cursor and separates queue intake from the turn', async () => {
    const { network, reads } = mockReads()
    const visit = vi.fn()
    const ui = render(h(ForkIntakeDetails, { keeper, parent, visit }))
    expect(network).not.toHaveBeenCalled()
    fireEvent.click(ui.getByRole('button', { name: /Fork 보기/ }))
    const open = await ui.findByRole('button', { name: /research #14/ })
    expect(reads).toHaveLength(1)
    expect(reads[0]!.pathname).toBe('/api/v1/keepers/research/forks')
    expect(Object.fromEntries(reads[0]!.searchParams)).toEqual({ view: 'parent', turn_ref: parent })
    expect(ui.getByText('합류 후 40초')).toBeTruthy()
    expect(ui.getByText('수신한 턴 2개')).toBeTruthy()
    fireEvent.click(open)
    expect(visit).toHaveBeenCalledWith(keeper, 'trace-one#14')
    fireEvent.click(ui.getByRole('button', { name: '이전 분기 보기' }))
    await ui.findByText('수신 미확인')
    expect(reads[1]!.searchParams.get('before')).toBe(ticket)
    expect(ui.queryByText(/합류 후/)).toBeNull()
    await act(async () => { bumpSessionEpoch() })
    expect(ui.queryByRole('region', { name: 'Fork 요청부터 수신까지' })).toBeNull()
  })
})
