import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import publishedArtifactDetailArtifact from '../__generated__/PublishedArtifactDetailQuery.graphql'
import publishedArtifactsListArtifact from '../__generated__/PublishedArtifactsListQuery.graphql'
import { authSession, registerWorkspaceTargets, resetAuthStateForTests } from '../core/auth'
import { buildGraphqlGetPath, GRAPHQL_GET_URL_LIMIT } from '../core/graphql-request'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { Schema } from '../lib/wire-schema'
import { makeSignedInSession } from '../test-support/auth-session'
import { persistedText } from '../test-support/persisted-documents'
import {
  isPublishedArtifactDetailGqlUrl,
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  makePublishedArtifactsListingGqlEnvelope,
  parseGqlVariables,
  toGqlPublishedArtifact,
} from '../test-support/published-artifacts-graphql'
import nativeInventory from './fixtures/published-artifacts-native.json'
import { get, getPublic, post } from './core'
import {
  ArtifactPublicationSchema,
  ArtifactWorkspaceReadUnattested,
  captureArtifactWorkspace,
  fetchPublicArtifact,
  fetchPublishedArtifact,
  fetchPublishedArtifacts,
  fetchWorkspacePublishedArtifact,
  publishArtifact,
  setPublishedArtifactShared,
} from './published-artifacts'
import { fetchArtifactChecks, resolveArtifactCheck, setArtifactCheck } from './published-artifact-checks'

vi.mock('./core', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./core')>()
  return {
    ...actual,
    DEFAULT_POST_TIMEOUT_MS: 30_000,
    get: vi.fn(),
    getPublic: vi.fn(),
    post: vi.fn(),
  }
})
beforeEach(() => {
  vi.resetAllMocks()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
})
afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
})

function gqlJsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

// Captured from the matching native server at cc06814, using owned reports.
// Published_artifact.revision_fields emits normalized_artifact_ref_to_json:
// the content-addressed digest is inside body._blob in every report projection.
describe('published artifact native wire contract', () => {
  it('captures the canonical health roots without deriving the MASC root from the base', async () => {
    vi.mocked(get).mockResolvedValueOnce({ paths: {
      effective_base_path: '/workspace-a', effective_masc_root: '/separate-runtime-root',
    } })
    expect(await captureArtifactWorkspace('/workspace-a')).toEqual({
      basePath: '/workspace-a', mascRoot: '/separate-runtime-root',
    })
  })

  it('refuses incomplete health workspace identity before publication', async () => {
    vi.mocked(get).mockResolvedValueOnce({ paths: { effective_base_path: '/workspace-a' } })
    await expect(captureArtifactWorkspace('/workspace-a')).rejects.toThrow()
    expect(post).not.toHaveBeenCalled()
  })

  it('admits the real catalog, document history and publication envelope via Relay GraphQL', async () => {
    const artifact = nativeInventory.artifacts[0]!
    const history = [artifact, { ...artifact, revision: 1 }]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return gqlJsonResponse(makePublishedArtifactsListingGqlEnvelope(nativeInventory))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        expect(parseGqlVariables(url)).toEqual({
          artifactId: artifact.id,
          revision: 2,
          expectedBasePath: null,
          expectedMascRoot: null,
        })
        return gqlJsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact,
          content: '# 원본\r\nΩ',
          media_refs: ['/api/v1/media/abc'],
          revisions: history,
          shared: false,
          share_version: 0,
        }))
      }
      return gqlJsonResponse({}, 404)
    }))
    const listing = await fetchPublishedArtifacts()
    expect(listing.artifacts).toHaveLength(2)
    const document = await fetchPublishedArtifact(artifact.id, '2')
    expect(document.artifact.body._blob.sha256).toBe(artifact.body._blob.sha256)
    expect(document.revisions[1]!.body._blob.sha256).toBe(artifact.body._blob.sha256)
    expect(document.content).toBe('# 원본\r\nΩ')
    expect(document.media_refs).toEqual(['/api/v1/media/abc'])
    expect(Schema.decodeUnknownSync(ArtifactPublicationSchema)({
      schema: 'masc.published_artifact.v1', artifact, revision_url: `${artifact.url}?revision=2`,
    }).artifact).toEqual(listing.artifacts[0])
  })

  it('uses the admitted native digest for shared check resolution and sends same-origin CSRF on check read/mutation', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => gqlJsonResponse(makePublishedArtifactsListingGqlEnvelope(nativeInventory))))
    const artifact = (await fetchPublishedArtifacts()).artifacts[0]!
    const check = { id: artifact.id, revision: artifact.revision, body_sha256: artifact.body._blob.sha256,
      checked: true, change_id: `check-${'c'.repeat(32)}`, changed_by: 'second-client', changed_at: '2026-10-21T08:44:18Z' }
    expect(resolveArtifactCheck(artifact, { checks: [check], diagnostics: [] })).toEqual({ kind: 'known', check })

    authSession.value = makeSignedInSession({ csrfToken: 'csrf-artifact-check' })
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET') {
        expect(url).toContain('/graphql?')
        expect(url).toContain('PublishedArtifactChecksQuery')
        expect(init?.credentials).toBe('same-origin')
        return new Response(JSON.stringify({
          data: {
            publishedArtifactChecks: {
              __typename: 'ArtifactChecksListing',
              checks: [{
                artifactId: check.id,
                revision: check.revision,
                bodySha256: check.body_sha256,
                state: check.checked ? 'CHECKED' : 'UNCHECKED',
                changeId: check.change_id,
                changedBy: check.changed_by,
                changedAt: check.changed_at,
              }],
              diagnostics: [],
            },
          },
        }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        })
      }
      expect(url).toBe('/api/v1/published-artifact-checks')
      expect(init?.credentials).toBe('same-origin')
      expect(method).toBe('POST')
      expect((init?.headers as Record<string, string>)['x-masc-csrf-token']).toBe('csrf-artifact-check')
      expect(JSON.parse(String(init?.body))).toEqual({
        id: artifact.id, revision: artifact.revision, body_sha256: check.body_sha256, checked: true, expected_change_id: null,
      })
      return new Response(JSON.stringify({ check }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      })
    })
    vi.stubGlobal('fetch', fetchMock)

    expect(await fetchArtifactChecks()).toEqual({ checks: [check], diagnostics: [] })
    expect(await setArtifactCheck(artifact, null, true)).toEqual(check)
    expect(fetchMock).toHaveBeenCalledTimes(2)
    expect(post).not.toHaveBeenCalled()
    expect(resolveArtifactCheck(artifact, { checks: [{ ...check, body_sha256: '0'.repeat(64) }], diagnostics: [] }).kind).toBe('unknown')
  })

  it('preserves multiple revisions of the same artifact without Relay store id collisions and surfaces ArtifactChecksUnavailable', async () => {
    const id = `artifact-${'f'.repeat(32)}`
    const rev1 = {
      id, revision: 1, body_sha256: '1'.repeat(64), checked: true,
      change_id: `check-${'1'.repeat(32)}`, changed_by: 'alice', changed_at: '2026-10-21T08:00:00Z',
    }
    const rev2 = {
      id, revision: 2, body_sha256: '2'.repeat(64), checked: false,
      change_id: `check-${'2'.repeat(32)}`, changed_by: 'bob', changed_at: '2026-10-21T09:00:00Z',
    }
    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      data: {
        publishedArtifactChecks: {
          __typename: 'ArtifactChecksListing',
          checks: [rev1, rev2].map((c) => ({
            artifactId: c.id,
            revision: c.revision,
            bodySha256: c.body_sha256,
            state: c.checked ? 'CHECKED' : 'UNCHECKED',
            changeId: c.change_id,
            changedBy: c.changed_by,
            changedAt: c.changed_at,
          })),
          diagnostics: [],
        },
      },
    }), { status: 200, headers: { 'content-type': 'application/json' } })))

    expect(await fetchArtifactChecks()).toEqual({ checks: [rev1, rev2], diagnostics: [] })

    vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({
      data: {
        publishedArtifactChecks: {
          __typename: 'ArtifactChecksUnavailable',
          detail: 'artifact checks directory unreadable',
        },
      },
    }), { status: 200, headers: { 'content-type': 'application/json' } })))

    await expect(fetchArtifactChecks()).rejects.toMatchObject({
      status: 500,
      errorCode: 'artifact_checks_unavailable',
      detail: 'artifact checks directory unreadable',
    })
  })

  it('publishes and reads linked material within the signed-in workspace', async () => {
    authSession.value = makeSignedInSession({ csrfToken: 'csrf-material' })
    registerWorkspaceTargets([{ id: 'work', label: 'Work', baseUrl: '/ws/work' }])
    const draft = { title: 'Run proof', summary: 'Run proof', format: 'markdown', content: '# Proof', goal_id: 'goal-1' } as const
    const { content, ...metadata } = draft
    const artifact = { ...nativeInventory.artifacts[0]!, ...metadata }
    const workspace = { basePath: '/workspace', mascRoot: '/runtime' }
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(init?.credentials).toBe('same-origin')
      const headers = new Headers(init?.headers)
      expect(headers.has('authorization')).toBe(false)
      if (init?.method === 'POST') {
        expect(String(input)).toBe('/ws/work/api/v1/published-artifacts')
        expect(headers.get('x-masc-csrf-token')).toBe('csrf-material')
        expect(JSON.parse(String(init.body))).toEqual({
          ...draft, expected_workspace: { base_path: '/workspace', masc_root: '/runtime' },
        })
        return Response.json({ schema: 'masc.published_artifact.v1', artifact, revision_url: artifact.url })
      }
      expect(String(input)).toContain('/ws/work/graphql?')
      expect(isPublishedArtifactDetailGqlUrl(String(input))).toBe(true)
      expect(parseGqlVariables(String(input))).toEqual({
        artifactId: artifact.id,
        revision: artifact.revision,
        expectedBasePath: null,
        expectedMascRoot: null,
      })
      return gqlJsonResponse(makePublishedArtifactDocumentGqlEnvelope({
        artifact,
        content,
        revisions: [artifact],
        shared: false,
        share_version: 0,
      }))
    })
    vi.stubGlobal('fetch', fetchMock)
    expect((await publishArtifact(draft, workspace)).artifact.goal_id).toBe(draft.goal_id)
    expect((await fetchPublishedArtifact(artifact.id, String(artifact.revision))).content).toBe(content)
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })

  it('refuses an invalid body digest in GraphQL listing payload', async () => {
    const badArtifact = toGqlPublishedArtifact({
      ...nativeInventory.artifacts[0]!,
      body: { _blob: { sha256: 'invalid-digest', bytes: 12 } },
    })
    vi.stubGlobal('fetch', vi.fn(async () => gqlJsonResponse({
      data: {
        publishedArtifacts: {
          __typename: 'PublishedArtifactsListing',
          publishedArtifacts: [badArtifact],
          diagnostics: [],
        },
      },
    })))
    await expect(fetchPublishedArtifacts()).rejects.toThrow()
  })

  it('does not bypass a refused artifact read with a static snapshot', async () => {
    const artifact = nativeInventory.artifacts[0]!
    const fetchMock = vi.fn<typeof fetch>(async () => gqlJsonResponse({ error: 'Unauthorized' }, 401))
    vi.stubGlobal('fetch', fetchMock)
    await expect(fetchPublishedArtifact(artifact.id, '2')).rejects.toMatchObject({ status: 401 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(isPublishedArtifactDetailGqlUrl(String(fetchMock.mock.calls[0]?.[0]))).toBe(true)
  })

  it('uses the explicitly anonymous transport for a public fixed revision', async () => {
    const artifact = nativeInventory.artifacts[0]!
    vi.mocked(getPublic).mockResolvedValueOnce({ artifact, content: '# public', revisions: [artifact], shared: true })
    expect((await fetchPublicArtifact(artifact.id, '2')).artifact.id).toBe(artifact.id)
    expect(getPublic).toHaveBeenCalledWith(`/api/v1/published-artifacts/${artifact.id}?revision=2`, { signal: undefined })
    expect(get).not.toHaveBeenCalled()
  })

  it('requires workspaceMatched=true attestation on an observed sharing document', async () => {
    const artifact = nativeInventory.artifacts[0]!
    const workspace = { basePath: '/workspace-a', mascRoot: '/runtime-a' }
    const data = { artifact, content: 'body', revisions: [artifact], shared: false, share_version: 0 }
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(gqlJsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...data, workspaceMatched: true })))
      .mockResolvedValueOnce(gqlJsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...data, workspaceMatched: false })))
    vi.stubGlobal('fetch', fetchMock)

    expect((await fetchWorkspacePublishedArtifact(artifact.id, '2', workspace)).artifact.id).toBe(artifact.id)
    const firstUrl = String(fetchMock.mock.calls[0]?.[0])
    expect(isPublishedArtifactDetailGqlUrl(firstUrl)).toBe(true)
    expect(parseGqlVariables(firstUrl)).toEqual({
      artifactId: artifact.id,
      revision: 2,
      expectedBasePath: '/workspace-a',
      expectedMascRoot: '/runtime-a',
    })

    await expect(fetchWorkspacePublishedArtifact(artifact.id, '2', workspace))
      .rejects.toBeInstanceOf(ArtifactWorkspaceReadUnattested)
  })

  it('surfaces typed GraphQL union refusals and rejects non-positive revisions before network dispatch', async () => {
    const artifact = nativeInventory.artifacts[0]!
    const fetchMock = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(gqlJsonResponse({
        data: { publishedArtifacts: { __typename: 'PublishedArtifactsUnavailable', message: 'store unavailable' } },
      }))
      .mockResolvedValueOnce(gqlJsonResponse({
        data: { publishedArtifact: { __typename: 'PublishedArtifactNotFound', artifactId: artifact.id } },
      }))
      .mockResolvedValueOnce(gqlJsonResponse({
        data: { publishedArtifact: { __typename: 'PublishedArtifactInvalidRequest', message: 'bad arg' } },
      }))
      .mockResolvedValueOnce(gqlJsonResponse({
        data: { publishedArtifact: { __typename: 'PublishedArtifactWorkspaceMismatch', message: 'wrong workspace' } },
      }))
      .mockResolvedValueOnce(gqlJsonResponse({
        data: { publishedArtifact: { __typename: 'PublishedArtifactUnavailable', message: 'disk error' } },
      }))
      .mockResolvedValueOnce(gqlJsonResponse({
        data: { publishedArtifact: { __typename: 'FutureVariant' } },
      }))
    vi.stubGlobal('fetch', fetchMock)

    await expect(fetchPublishedArtifacts()).rejects.toMatchObject({ status: 500, errorCode: 'published_artifacts_unavailable', detail: 'store unavailable' })
    await expect(fetchPublishedArtifact(artifact.id, undefined)).rejects.toMatchObject({ status: 404, errorCode: 'artifact_not_found' })
    await expect(fetchPublishedArtifact(artifact.id, undefined)).rejects.toMatchObject({ status: 400, errorCode: 'invalid_request', detail: 'bad arg' })
    await expect(fetchPublishedArtifact(artifact.id, undefined, undefined, { basePath: '/a', mascRoot: '/b' }))
      .rejects.toMatchObject({ status: 409, errorCode: 'workspace_precondition_failed', detail: 'wrong workspace' })
    await expect(fetchPublishedArtifact(artifact.id, undefined)).rejects.toMatchObject({ status: 500, errorCode: 'artifact_unavailable', detail: 'disk error' })
    await expect(fetchPublishedArtifact(artifact.id, undefined)).rejects.toThrow(/알 수 없는 아티팩트 문서 응답 형식/)

    const callsBeforeInvalidRev = fetchMock.mock.calls.length
    await expect(fetchPublishedArtifact(artifact.id, '0')).rejects.toMatchObject({ status: 400, errorCode: 'invalid_revision' })
    await expect(fetchPublishedArtifact(artifact.id, 'abc')).rejects.toMatchObject({ status: 400, errorCode: 'invalid_revision' })
    expect(fetchMock.mock.calls.length).toBe(callsBeforeInvalidRev)
  })

  it('keeps Relay GET query URLs well under GRAPHQL_GET_URL_LIMIT without bare id fields', () => {
    const listText = persistedText(publishedArtifactsListArtifact)
    const detailText = persistedText(publishedArtifactDetailArtifact)
    expect(buildGraphqlGetPath({ kind: 'text', text: listText }, {}, 'PublishedArtifactsListQuery').length)
      .toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
    expect(buildGraphqlGetPath({ kind: 'text', text: detailText }, {
      artifactId: `artifact-${'a'.repeat(32)}`,
      revision: 1,
      expectedBasePath: '/workspace',
      expectedMascRoot: '/workspace/.masc',
    }, 'PublishedArtifactDetailQuery').length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)
    expect(listText).not.toMatch(/\bid\b/)
    expect(detailText).not.toMatch(/\bid\b/)
  })

  it('keeps cancellation while refusing an unauthenticated static fallback', async () => {
    const artifact = nativeInventory.artifacts[0]!, signal = new AbortController().signal
    const fetchMock = vi.fn<typeof fetch>(async () => gqlJsonResponse({ error: 'Unauthorized' }, 401))
    vi.stubGlobal('fetch', fetchMock)
    await expect(fetchPublishedArtifact(artifact.id, '2', signal, undefined, true)).rejects.toMatchObject({ status: 401 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
  })

  it('toggles per-artifact external sharing via /api/v1/published-artifact-shares', async () => {
    const artifact = nativeInventory.artifacts[0]!
    const workspace = { basePath: '/workspace', mascRoot: '/workspace/.masc' }
    const operation = { id: artifact.id, shared: true, expectedVersion: 0, operationId: '01890e2a-4c8e-7b21-9f3c-000000000031',
      expectedArtifactRevision: artifact.revision, expectedArtifactSha256: artifact.body._blob.sha256 }
    const reply = { id: artifact.id, receipt: { operation_id: operation.operationId, expected_version: 0,
      expected_artifact_revision: operation.expectedArtifactRevision, expected_artifact_sha256: operation.expectedArtifactSha256,
      publication_matches: true, requested: true, outcome: 'applied', snapshot: { version: 1, shared: true } }, current: { version: 2, shared: false } }
    vi.mocked(post).mockResolvedValueOnce(reply)
    expect(await setPublishedArtifactShared(operation, workspace)).toEqual(reply)
    expect(post).toHaveBeenCalledWith('/api/v1/published-artifact-shares', {
      id: artifact.id, shared: true, operation_id: operation.operationId, expected_version: 0,
      expected_artifact_revision: operation.expectedArtifactRevision, expected_artifact_sha256: operation.expectedArtifactSha256,
      expected_workspace: { base_path: workspace.basePath, masc_root: workspace.mascRoot },
    }, { 'x-masc-expected-base-path': workspace.basePath, 'x-masc-expected-masc-root': workspace.mascRoot }, 30_000, undefined, true)
  })

  it('keeps an old conflict receipt separate from the current sharing state', async () => {
    const id = nativeInventory.artifacts[0]!.id
    const workspace = { basePath: '/workspace', mascRoot: '/workspace/.masc' }
    const operation = { id, shared: true, expectedVersion: 0, operationId: '01890e2a-4c8e-7b21-9f3c-000000000032',
      expectedArtifactRevision: 2, expectedArtifactSha256: 'a'.repeat(64) }
    const reply = { id, receipt: { operation_id: operation.operationId, expected_version: 0,
      expected_artifact_revision: 2, expected_artifact_sha256: 'a'.repeat(64), publication_matches: true,
      requested: true, outcome: 'conflict', snapshot: { version: 1, shared: false } }, current: { version: 2, shared: true } }
    vi.mocked(post).mockRejectedValueOnce(Object.assign(new Error('conflict'), { status: 409, responseData: reply }))
    expect(await setPublishedArtifactShared(operation, workspace)).toEqual(reply)
  })

  it('recognizes a publication conflict without requiring the share version to change', async () => {
    const id = nativeInventory.artifacts[0]!.id
    const workspace = { basePath: '/workspace', mascRoot: '/workspace/.masc' }
    const operation = { id, shared: true, expectedVersion: 0, operationId: '01890e2a-4c8e-7b21-9f3c-000000000033',
      expectedArtifactRevision: 2, expectedArtifactSha256: 'a'.repeat(64) }
    const reply = { id, receipt: { operation_id: operation.operationId, expected_version: 0,
      expected_artifact_revision: 2, expected_artifact_sha256: 'a'.repeat(64), publication_matches: false,
      requested: true, outcome: 'conflict', snapshot: { version: 0, shared: false } }, current: { version: 0, shared: false } }
    vi.mocked(post).mockRejectedValueOnce(Object.assign(new Error('conflict'), { status: 409, responseData: reply }))
    expect(await setPublishedArtifactShared(operation, workspace)).toEqual(reply)
  })

  it('rejects a receipt that contradicts the current state at the same version', async () => {
    const id = nativeInventory.artifacts[0]!.id
    const workspace = { basePath: '/workspace', mascRoot: '/workspace/.masc' }
    const operation = { id, shared: true, expectedVersion: 0, operationId: '01890e2a-4c8e-7b21-9f3c-000000000034',
      expectedArtifactRevision: 2, expectedArtifactSha256: 'a'.repeat(64) }
    vi.mocked(post).mockResolvedValueOnce({ id, receipt: { operation_id: operation.operationId, expected_version: 0,
      expected_artifact_revision: 2, expected_artifact_sha256: 'a'.repeat(64), publication_matches: true,
      requested: true, outcome: 'applied', snapshot: { version: 1, shared: true } }, current: { version: 1, shared: false } })
    await expect(setPublishedArtifactShared(operation, workspace)).rejects.toThrow()
    expect(post).toHaveBeenCalledTimes(1)
  })

  it('reports a workspace refusal for this attempt without claiming the operation settled', async () => {
    const id = nativeInventory.artifacts[0]!.id
    const workspace = { basePath: '/workspace', mascRoot: '/workspace/.masc' }
    const operation = { id, shared: true, expectedVersion: 0, operationId: '01890e2a-4c8e-7b21-9f3c-000000000034',
      expectedArtifactRevision: 2, expectedArtifactSha256: 'a'.repeat(64) }
    vi.mocked(post).mockRejectedValueOnce(Object.assign(new Error('conflict'), {
      status: 409, responseData: { code: 'workspace_precondition_failed' },
    }))
    await expect(setPublishedArtifactShared(operation, workspace)).rejects.toThrow(/이번 시도.*다른 시도는 미확인/)
  })
})
