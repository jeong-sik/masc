import { afterEach, describe, expect, it, vi } from 'vitest'
import rosterQuery, { type KeepersApiRosterQuery } from '../__generated__/KeepersApiRosterQuery.graphql'
import { fetchRelayQuery, resetRelayEnvironmentForTest } from './relay-environment'
import { reloadOnceForUnknownDocument } from './unknown-document'

vi.mock('./unknown-document', async importOriginal => ({
  ...await importOriginal<typeof import('./unknown-document')>(),
  reloadOnceForUnknownDocument: vi.fn(),
}))

function answer400(code: string): typeof fetch {
  return vi.fn(async () => new Response(
    JSON.stringify({ errors: [{ message: 'm', extensions: { code } }] }),
    { status: 400, headers: { 'Content-Type': 'application/json' } },
  )) as typeof fetch
}

describe('a Relay read answered UNKNOWN_DOCUMENT', () => {
  afterEach(() => {
    vi.mocked(reloadOnceForUnknownDocument).mockClear()
    resetRelayEnvironmentForTest()
  })

  it('asks the tab to read the bundle again', async () => {
    const res = await fetchRelayQuery<KeepersApiRosterQuery>(rosterQuery, {}, { fetchImpl: answer400('UNKNOWN_DOCUMENT') })
    expect(res.ok).toBe(false)
    expect(reloadOnceForUnknownDocument).toHaveBeenCalledTimes(1)
  })

  it('leaves the tab alone on any other refusal', async () => {
    const res = await fetchRelayQuery<KeepersApiRosterQuery>(rosterQuery, {}, { fetchImpl: answer400('DOCUMENTS_UNAVAILABLE') })
    expect(res.ok).toBe(false)
    expect(reloadOnceForUnknownDocument).not.toHaveBeenCalled()
  })
})
