// @vitest-environment jsdom

import { html } from 'htm/preact'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ArtifactShareControl, artifactShareUrl } from './artifact-share'

const ID = `artifact-${'a'.repeat(32)}`
const SHA = 'b'.repeat(64)
const NEWER_SHA = 'c'.repeat(64)
const PATHS = { effective_base_path: '/ws', effective_masc_root: '/ws/.masc' }

function revision(number: number, sha256: string) {
  return {
    revision: number, title: 'Report', summary: '', format: 'markdown', author: 'sangsu',
    created_at: '2026-12-01T00:00:00Z', body: { _blob: { sha256 } }, task_id: null, goal_id: null,
  }
}

function documentBody(shared: boolean, version: number, latest = { number: 1, sha256: SHA }) {
  const selected = revision(latest.number, latest.sha256)
  return {
    artifact: { ...selected, id: ID, url: `/dashboard/#/knowledge/artifacts/${ID}` },
    content: 'body', revisions: [selected], shared, share_version: version,
  }
}

interface Server {
  readonly posts: Record<string, unknown>[]
  readonly csrfSent: (string | null)[]
  shared: boolean
  version: number
  latest: { number: number; sha256: string }
  postStatus: number
}

function startServer(initial: Partial<Server> = {}): Server {
  const server: Server = {
    posts: [], csrfSent: [], shared: false, version: 0, latest: { number: 1, sha256: SHA }, postStatus: 200, ...initial,
  }
  vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
    const url = String(input)
    const reply = (body: unknown, status = 200, headers: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', ...headers } })
    if (url.includes('/health?full=1')) return reply({ paths: PATHS })
    if (url.endsWith('/api/v1/published-artifact-shares')) {
      const sent = JSON.parse(String(init?.body)) as Record<string, unknown>
      server.posts.push(sent)
      server.csrfSent.push(new Headers(init?.headers).get('x-masc-csrf-token'))
      server.shared = sent.shared as boolean
      server.version += 1
      // A refused status here stands for a reply lost after the write was applied.
      if (server.postStatus !== 200) return reply({ error: 'no' }, server.postStatus)
      return reply({
        id: ID,
        receipt: {
          operation_id: sent.operation_id, expected_version: sent.expected_version,
          expected_artifact_revision: sent.expected_artifact_revision,
          expected_artifact_sha256: sent.expected_artifact_sha256,
          publication_matches: true, requested: sent.shared, outcome: 'applied',
          snapshot: { version: server.version, shared: server.shared },
        },
        current: { version: server.version, shared: server.shared },
      })
    }
    if (url.includes(`/api/v1/published-artifacts/${ID}`)) {
      return reply(documentBody(server.shared, server.version, server.latest), 200, { 'x-masc-workspace-read': 'matched-v1' })
    }
    return reply({}, 404)
  }))
  return server
}

function renderControl(options: { canManage?: boolean; shared?: boolean; version?: number } = {}) {
  const onNewerRevision = vi.fn()
  const view = render(html`
    <${ArtifactShareControl}
      artifactId=${ID}
      latestShown=${{ revision: 1, sha256: SHA }}
      initial=${{ shared: options.shared ?? false, version: options.version ?? 0 }}
      canManage=${options.canManage ?? true}
      onNewerRevision=${onNewerRevision}
    />
  `)
  return { view, onNewerRevision }
}

const pressed = (element: HTMLElement) => element.getAttribute('aria-pressed')

beforeEach(() => {
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('ArtifactShareControl', () => {
  it('turns sharing on with the latest revision and share version the server holds', async () => {
    const server = startServer()
    const { view } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(1)
    // The server refuses a change made with the session cookie unless this header comes with it.
    expect(server.csrfSent).toEqual(['csrf-test-token'])
    expect(server.posts[0]).toMatchObject({
      id: ID, shared: true, expected_version: 0, expected_artifact_revision: 1, expected_artifact_sha256: SHA,
      expected_workspace: { base_path: '/ws', masc_root: '/ws/.masc' },
    })
    expect(view.queryByTestId('artifact-share-copy')).not.toBeNull()
  })

  it('does not turn sharing on over a revision the page never showed', async () => {
    const server = startServer({ latest: { number: 2, sha256: NEWER_SHA } })
    const { view, onNewerRevision } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onNewerRevision).toHaveBeenCalledTimes(1))
    expect(server.posts).toHaveLength(0)
  })

  it('turns sharing off even when a newer revision exists', async () => {
    const server = startServer({ shared: true, version: 3, latest: { number: 2, sha256: NEWER_SHA } })
    const { view } = renderControl({ shared: true, version: 3 })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false'))
    expect(server.posts[0]).toMatchObject({ shared: false, expected_version: 3, expected_artifact_revision: 2 })
  })

  it('reads the state back after an uncertain change and sends nothing again', async () => {
    const server = startServer({ postStatus: 503 })
    const { view } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(1)
  })

  it('gives a member the badge and link of a shared artifact but no toggle', () => {
    const { view } = renderControl({ canManage: false, shared: true, version: 1 })
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
    expect(view.queryByTestId('artifact-share-badge')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-copy')).not.toBeNull()
  })

  it('links readers to the API path of the artifact', () => {
    expect(artifactShareUrl(ID, 'https://example.test')).toBe(`https://example.test/api/v1/published-artifacts/${ID}`)
  })
})
