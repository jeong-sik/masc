import { commitMutation } from 'relay-runtime'
import { afterEach, describe, expect, it, vi } from 'vitest'
import rosterQuery, { type KeepersApiRosterQuery } from '../__generated__/KeepersApiRosterQuery.graphql'
import deleteMutation, { type WebPushDeviceDeleteMutation } from '../__generated__/WebPushDeviceDeleteMutation.graphql'
import { resetAuthStateForTests } from './auth'
import {
  compactGraphqlQuery,
  fetchRelayQuery,
  getRelayEnvironment,
  resetRelayEnvironmentForTest,
} from './relay-environment'

const { bundleHash } = vi.hoisted(() => ({ bundleHash: 'b'.repeat(64) }))

// A tab of a build. Tests run without a bundle hash (vitest.config.ts).
vi.mock('./graphql-document', async importOriginal => ({
  ...await importOriginal<typeof import('./graphql-document')>(),
  BUNDLE_HASH: bundleHash,
}))

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

/** A server that holds other documents than this tab: it answers texts only. */
function serverOfAnotherBundle(data: unknown) {
  const sent: { readonly method: string; readonly document: Record<string, unknown> }[] = []
  const fetchImpl = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const method = init?.method ?? 'GET'
    const document: Record<string, unknown> = typeof init?.body === 'string'
      ? JSON.parse(init.body)
      : Object.fromEntries(new URL(String(input), 'http://x').searchParams)
    sent.push({ method, document })
    return 'documentId' in document
      ? json({ errors: [{ message: 'unknown document', extensions: { code: 'UNKNOWN_DOCUMENT' } }] }, 400)
      : json({ data }, 200)
  })
  return { sent, fetchImpl: fetchImpl as typeof fetch }
}

afterEach(() => {
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

describe('a tab whose server does not know its document ids', () => {
  it('reads by id, then by text, and shows the answer to the text', async () => {
    const { sent, fetchImpl } = serverOfAnotherBundle({ keepers: null })
    const variables = { fresh: null, name: 'a', offset: null }
    const res = await fetchRelayQuery<KeepersApiRosterQuery>(rosterQuery, variables, { fetchImpl })
    expect(res.ok).toBe(true)
    const rest = { variables: JSON.stringify(variables), operationName: 'KeepersApiRosterQuery' }
    expect(sent).toEqual([
      { method: 'GET', document: { documentId: `masc-dashboard~${bundleHash}~${rosterQuery.params.id}`, ...rest } },
      { method: 'GET', document: { query: compactGraphqlQuery(rosterQuery.params.text ?? ''), ...rest } },
    ])
  })

  it('sends a mutation by id, then by text', async () => {
    const { sent, fetchImpl } = serverOfAnotherBundle({ deleteWebPushSubscription: true })
    const deleted = await new Promise<boolean>((resolve, reject) => {
      commitMutation<WebPushDeviceDeleteMutation>(getRelayEnvironment(), {
        mutation: deleteMutation,
        variables: { id: 'x' },
        cacheConfig: { force: true, metadata: { fetchImpl } },
        onCompleted: response => { resolve(response.deleteWebPushSubscription) },
        onError: reject,
      })
    })
    expect(deleted).toBe(true)
    const rest = { variables: { id: 'x' }, operationName: 'WebPushDeviceDeleteMutation' }
    expect(sent).toEqual([
      { method: 'POST', document: { documentId: `masc-dashboard~${bundleHash}~${deleteMutation.params.id}`, ...rest } },
      { method: 'POST', document: { query: deleteMutation.params.text, ...rest } },
    ])
  })
})
