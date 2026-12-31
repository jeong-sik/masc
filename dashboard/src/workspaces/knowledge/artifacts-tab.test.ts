// @vitest-environment jsdom

import { graphqlOperation } from '../../test-support/graphql-request'
import type { ArtifactFormat } from '../../api/artifact-format'
import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, type AuthSession } from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { resetRouterForTests } from '../../routes/router'
import { viewportWidth } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import {
  isPublishedArtifactDetailGqlUrl,
  isPublishedArtifactsListGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  makePublishedArtifactsListingGqlEnvelope,
  parseGqlVariables,
} from '../../test-support/published-artifacts-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { ArtifactsTab } from './artifacts-tab'
import { artifactSaveInFlight, unsavedArtifactEdits } from './artifact-unsaved-edits'

const PNG_1X1 = Uint8Array.from(atob(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII=',
), byte => byte.charCodeAt(0))

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

/**
 * For a check that something did not happen, when nothing on screen says the code has finished. What these tests
 * wait on is answered from memory, so a few turns of the event loop run it to its end.
 */
async function settle() {
  for (let turn = 0; turn < 5; turn += 1) await new Promise<void>((resolve) => setTimeout(resolve, 0))
}

function makeArtifactSummary(id: string, title: string, format: ArtifactFormat = 'html') {
  return {
    id,
    revision: 1,
    title,
    summary: 'Artifact summary',
    format,
    author: 'sangsu',
    created_at: '2026-11-27T05:00:00Z',
    body: { _blob: { sha256: 'a'.repeat(64), bytes: 512 } },
    task_id: null,
    goal_id: null,
  }
}

beforeEach(() => {
  resourceCache.clearAll()
  clearWorkspaceMediaCache()
  authSession.value = makeSignedInSession({ role: 'admin' })
  bumpSessionEpoch()
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  clearWorkspaceMediaCache()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('ArtifactsTab RBAC access control', () => {
  it('allows Worker members to list/read artifacts and denies Player with zero fetches', async () => {
    const artId = `artifact-${'4'.repeat(32)}`
    const seenUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      seenUrls.push(url)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [makeArtifactSummary(artId, 'Report', 'markdown')], diagnostics: [] })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact: makeArtifactSummary(artId, 'Report', 'markdown'), content: 'Worker readable body', revisions: [] })))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))

    // Worker can list & read published artifacts
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-member', displayName: 'member' })
    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => expect(view.container.textContent).toContain('Worker readable body'))

    // Player is denied with zero fetches
    cleanup()
    resourceCache.clearAll()
    seenUrls.length = 0
    authSession.value = makePlayerSession()
    const playerView = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => expect(playerView.queryByTestId('artifacts-admin-locked')).not.toBeNull())
    expect(seenUrls).toEqual([])
  })
})

describe('ArtifactsTab sandboxed HTML media hydration', () => {
  it('gates srcDoc until workspace media resolves, keeps sandbox="", preserves DOCTYPE, and uses same-origin cookie auth', async () => {
    const artId = `artifact-${'1'.repeat(32)}`
    const mediaPath = `/api/v1/media/${'b'.repeat(64)}`
    let resolveMedia!: (res: Response) => void
    let mediaInit: RequestInit | undefined

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [makeArtifactSummary(artId, 'Visual Report', 'html')],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Visual Report', 'html'),
          content: `<!DOCTYPE html><html><body><h1>Visual</h1><img src="${mediaPath}" alt="Chart"><script>alert(1)</script></body></html>`,
          revisions: [],
        })))
      }
      if (url.endsWith(mediaPath)) {
        mediaInit = init
        return new Promise<Response>((resolve) => { resolveMedia = resolve })
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    // While media is in flight: iframe MUST NOT mount yet (zero pre-hydration 401 flash!)
    await waitFor(() => {
      expect(view.queryByTestId('artifact-media-hydrating')).not.toBeNull()
    })
    expect(view.container.querySelector('iframe.kn-artifact-frame')).toBeNull()
    expect(mediaInit?.credentials).toBe('same-origin')
    expect(new Headers(mediaInit?.headers).get('Authorization')).toBeNull()

    // Resolve media fetch -> iframe mounts with strict sandbox="" and inline data: URI
    resolveMedia(new Response(PNG_1X1, { status: 200, headers: { 'Content-Type': 'image/png' } }))

    await waitFor(() => {
      const iframe = view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
      expect(iframe).not.toBeNull()
      expect(iframe?.getAttribute('sandbox')).toBe('')
      const srcDoc = iframe?.getAttribute('srcdoc') ?? iframe?.srcdoc ?? ''
      expect(srcDoc.startsWith('<!DOCTYPE html>\n')).toBe(true)
      expect(srcDoc).toContain('data:image/png;base64,')
      expect(srcDoc).not.toContain(mediaPath)
    })
  })

  it('shows honest warning and strips unresolvable media src when media fetch fails', async () => {
    const artId = `artifact-${'2'.repeat(32)}`
    const missingMedia = `/api/v1/media/${'c'.repeat(64)}`

    const fetchMock = vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [makeArtifactSummary(artId, 'Broken Img Report', 'html')],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Broken Img Report', 'html'),
          content: `<html><body><img src="${missingMedia}" alt="Missing"></body></html>`,
          revisions: [],
        })))
      }
      if (url.endsWith(missingMedia)) {
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-media-warning')?.textContent).toContain('이미지 1건을 불러오지 못했습니다')
      const iframe = view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
      expect(iframe?.getAttribute('sandbox')).toBe('')
      const srcDoc = iframe?.getAttribute('srcdoc') ?? iframe?.srcdoc ?? ''
      expect(srcDoc).not.toContain(missingMedia)
    })
  })

  it('aborts in-flight HTML media hydration cleanly when sessionEpoch bumps or component unmounts', async () => {
    const artId = `artifact-${'3'.repeat(32)}`
    const mediaPath = `/api/v1/media/${'d'.repeat(64)}`
    let mediaSignal: AbortSignal | undefined

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [makeArtifactSummary(artId, 'Slow Report', 'html')],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Slow Report', 'html'),
          content: `<html><body><img src="${mediaPath}"></body></html>`,
          revisions: [],
        })))
      }
      if (url.endsWith(mediaPath)) {
        mediaSignal = init?.signal ?? undefined
        return new Promise<Response>(() => undefined)
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(mediaSignal).toBeDefined()
    })
    bumpSessionEpoch()
    expect(mediaSignal?.aborted).toBe(true)
    view.unmount()
  })
})

describe('ArtifactsTab check toggle and Markdown collaborative draft entrypoint', () => {
  it('renders ✓ check toggle wired to /api/v1/published-artifact-checks and shows Draft edit button only on Markdown', async () => {
    const mdId = `artifact-${'4'.repeat(32)}`
    const sha = 'a'.repeat(64)
    let checked = false

    const fetchMock = vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [makeArtifactSummary(mdId, 'Markdown Spec', 'markdown')],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === mdId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(mdId, 'Markdown Spec', 'markdown'),
          content: '# Markdown Spec\n\nBody text\n',
          revisions: [],
        })))
      }
      if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
        return Promise.resolve(jsonResponse({
          data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
        }))
      }
      if (url.endsWith('/api/v1/published-artifact-checks') && init?.method === 'POST') {
        expect(init.credentials).toBe('same-origin')
        expect((init.headers as Record<string, string>)['x-masc-csrf-token']).toBe('csrf-test-token')
        checked = true
        return Promise.resolve(jsonResponse({
          check: {
            id: mdId,
            revision: 1,
            body_sha256: sha,
            checked: true,
            change_id: `check-${'1'.repeat(32)}`,
            changed_by: 'operator',
            changed_at: '2026-12-01T00:00:00Z',
          },
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-check-toggle')).not.toBeNull()
      expect(view.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
      expect(view.queryByTestId('document-tabs')).not.toBeNull()
    })

    // A phone opens one artifact from the list: no strip of open ones.
    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      expect(view.queryByTestId('document-tabs')).toBeNull()
      expect(view.queryByTestId('artifact-check-toggle')).not.toBeNull()
    } finally {
      await act(async () => { viewportWidth.value = width })
    }

    const toggle = view.getByTestId('artifact-check-toggle')
    expect(toggle.getAttribute('aria-pressed')).toBe('false')
    toggle.click()

    await waitFor(() => {
      expect(checked).toBe(true)
      expect(view.getByTestId('artifact-check-toggle').getAttribute('aria-pressed')).toBe('true')
      expect(view.queryByTestId(`artifact-row-checked-${mdId}`)).not.toBeNull()
    })
  })

  it('gives the reason the checks could not be read and offers no toggle meanwhile', async () => {
    const mdId = `artifact-${'5'.repeat(32)}`
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [makeArtifactSummary(mdId, 'Markdown Spec', 'markdown')],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === mdId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(mdId, 'Markdown Spec', 'markdown'),
          content: '# Markdown Spec\n\nBody text\n',
          revisions: [],
        })))
      }
      if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
        return Promise.resolve(jsonResponse({ errors: [{ message: 'checks store locked' }] }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await view.findByText(/checks store locked/)
    await view.findByTestId('artifact-open-draft-btn')
    expect(view.queryByTestId('artifact-check-toggle')).toBeNull()
  })

  it('tracks toggleCheck busy state per artifact ID and blocks same-tick double-submit', async () => {
    const artA = `artifact-${'a'.repeat(32)}`
    const artB = `artifact-${'b'.repeat(32)}`
    const sha = 'a'.repeat(64)
    const pendingById = new Map<string, Array<(res: Response) => void>>()
    const postCounts = new Map<string, number>()

    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [
            makeArtifactSummary(artA, 'Artifact Alpha', 'markdown'),
            makeArtifactSummary(artB, 'Artifact Beta', 'markdown'),
          ],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const id = String(parseGqlVariables(url).artifactId ?? '')
        const title = id === artA ? 'Artifact Alpha' : 'Artifact Beta'
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(id, title, 'markdown'),
          content: `# ${title}\n`,
          revisions: [],
        })))
      }
      if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
        return Promise.resolve(jsonResponse({
          data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
        }))
      }
      if (url.endsWith('/api/v1/published-artifact-checks') && init?.method === 'POST') {
        const body = JSON.parse(String(init.body ?? '{}')) as { id?: string }
        const id = body.id ?? ''
        postCounts.set(id, (postCounts.get(id) ?? 0) + 1)
        return new Promise<Response>((resolve) => {
          const list = pendingById.get(id) ?? []
          list.push(resolve)
          pendingById.set(id, list)
        })
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artA} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    const toggleA = await view.findByTestId('artifact-check-toggle') as HTMLButtonElement
    // 1. Same-tick double-click on A sends only 1 POST
    act(() => {
      toggleA.click()
      toggleA.click()
    })
    await waitFor(() => expect(pendingById.get(artA)?.length).toBe(1))
    expect(postCounts.get(artA)).toBe(1)
    expect(toggleA.disabled).toBe(true)

    // 2. Switch to Artifact B and toggle B while A is still pending
    const rowB = await view.findByText('Artifact Beta')
    fireEvent.click(rowB.closest('button')!)
    await waitFor(() => {
      const toggleB = view.getByTestId('artifact-check-toggle') as HTMLButtonElement
      expect(view.container.textContent).toContain(artB)
      expect(toggleB.disabled).toBe(false)
    })
    fireEvent.click(view.getByTestId('artifact-check-toggle'))
    await waitFor(() => expect(pendingById.get(artB)?.length).toBe(1))
    expect((view.getByTestId('artifact-check-toggle') as HTMLButtonElement).disabled).toBe(true)

    // 3. Resolve A first -> B must stay disabled until B settles
    await act(async () => {
      pendingById.get(artA)![0]!(jsonResponse({
        check: {
          id: artA,
          revision: 1,
          body_sha256: sha,
          checked: true,
          change_id: `check-${'1'.repeat(32)}`,
          changed_by: 'operator',
          changed_at: '2026-12-01T00:00:00Z',
        },
      }))
      await Promise.resolve()
    })
    expect((view.getByTestId('artifact-check-toggle') as HTMLButtonElement).disabled).toBe(true)

    // 4. Resolve B -> B becomes enabled and marked checked
    await act(async () => {
      pendingById.get(artB)![0]!(jsonResponse({
        check: {
          id: artB,
          revision: 1,
          body_sha256: sha,
          checked: true,
          change_id: `check-${'2'.repeat(32)}`,
          changed_by: 'operator',
          changed_at: '2026-12-01T00:00:00Z',
        },
      }))
      await Promise.resolve()
    })
    await waitFor(() => {
      const toggleB = view.getByTestId('artifact-check-toggle') as HTMLButtonElement
      expect(toggleB.disabled).toBe(false)
      expect(toggleB.getAttribute('aria-pressed')).toBe('true')
    })
  })

  it('opens draft editor without render loop and preserves unsaved edits across tab switches and other screens', async () => {
    const artA = 'artifact-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    const artB = 'artifact-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
    const blockA = '01950000-0000-7000-8000-0000000000a1'
    const genA = '01950000-0000-7000-8000-0000000000f1'
    let openDraftCalls = 0
    const heldSave: { answer: (response: Response) => void } = { answer: () => undefined }
    let savedRequest: string | undefined
    const committed = {
      mode: 'full', target: { artifact_id: artA, generation: genA },
      base_publication: 1, base_sha256: 'a'.repeat(64), rev: 1,
      blocks: [{
        id: blockA,
        parent: null,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'saved while leaving' }] },
        rev: 1,
        edited_by: 'dashboard',
        edited_at: '2026-12-01T00:00:01Z',
      }],
      content: 'saved while leaving', threads: [],
      next_request_id: '01950000-0000-7000-8000-0000000000e2',
    }

    const fetchMock = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [
            {
              id: artB,
              revision: 1,
              title: 'Artifact B',
              summary: 'Second doc',
              format: 'markdown',
              author: 'architect',
              created_at: '2026-12-01T00:00:00Z',
              bytes: 32,
              sha256: 'b'.repeat(64),
            },
            {
              id: artA,
              revision: 1,
              title: 'Artifact A',
              summary: 'First doc',
              format: 'markdown',
              author: 'architect',
              created_at: '2026-12-01T00:00:00Z',
              bytes: 32,
              sha256: 'a'.repeat(64),
            },
          ],
          diagnostics: [],
        })))
      }
      if (url.endsWith('/api/v1/published-artifacts/checks')) {
        return Promise.resolve(jsonResponse({ ok: true, count: 0, checks: [] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artA) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: {
            id: artA,
            revision: 1,
            title: 'Artifact A',
            summary: 'First doc',
            format: 'markdown',
            author: 'architect',
            created_at: '2026-12-01T00:00:00Z',
            bytes: 32,
            sha256: 'a'.repeat(64),
          },
          content: 'server text A',
          revisions: [{ revision: 1, title: 'Artifact A', created_at: '2026-12-01T00:00:00Z', sha256: 'a'.repeat(64) }],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artB) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: {
            id: artB,
            revision: 1,
            title: 'Artifact B',
            summary: 'Second doc',
            format: 'markdown',
            author: 'architect',
            created_at: '2026-12-01T00:00:00Z',
            bytes: 32,
            sha256: 'b'.repeat(64),
          },
          content: 'server text B',
          revisions: [{ revision: 1, title: 'Artifact B', created_at: '2026-12-01T00:00:00Z', sha256: 'b'.repeat(64) }],
        })))
      }
      if (method === 'POST' && url.endsWith(`/api/v1/artifact-drafts/${artA}/saves`)) {
        savedRequest = JSON.parse(String(init?.body)).request
        return new Promise<Response>((resolve) => { heldSave.answer = resolve })
      }
      if (method === 'GET' && url.endsWith(`/api/v1/artifact-drafts/${artA}`) && savedRequest) {
        return Promise.resolve(jsonResponse(committed))
      }
      if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
        openDraftCalls += 1
        if (savedRequest) return Promise.resolve(jsonResponse(committed))
        return Promise.resolve(jsonResponse({
          mode: 'full',
          target: { artifact_id: artA, generation: genA },
          base_publication: 1,
          base_sha256: 'a'.repeat(64),
          rev: 0,
          blocks: [
            {
              id: blockA,
              parent: null,
              body: { kind: 'paragraph', text: [{ kind: 'text', text: 'server text A' }] },
              rev: 0,
              edited_by: 'architect',
              edited_at: '2026-12-01T00:00:00Z',
            },
          ],
          content: 'server text A',
          threads: [],
          next_request_id: '01950000-0000-7000-8000-0000000000e1',
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })
    vi.stubGlobal('fetch', fetchMock)

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artA} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
    })

    // Open draft editor from ArtifactsTab (regression for P0-1 infinite render loop)
    view.getByTestId('artifact-open-draft-btn').click()

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${blockA}`)).not.toBeNull()
    })
    // Allow microtasks/effects to settle and ensure no runaway re-renders
    await new Promise((r) => setTimeout(r, 30))
    expect(openDraftCalls).toBe(1)

    // Type unsaved text in Artifact A
    const textareaA = view.getByTestId(`draft-block-input-${blockA}`) as HTMLTextAreaElement
    textareaA.value = 'unsaved edit in A'
    textareaA.dispatchEvent(new Event('input', { bubbles: true }))

    await waitFor(() => {
      expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).not.toBeNull()
    })

    // Switch to Artifact B via master list (regression for P1-3 silent loss on tab switch)
    const rowB = Array.from(view.container.querySelectorAll('.kn-row-btn'))
      .find((el) => el.textContent?.includes('Artifact B')) as HTMLButtonElement | undefined
    expect(rowB).toBeDefined()
    rowB!.click()

    await waitFor(() => {
      expect(view.container.textContent).toContain('server text B')
    })
    // Artifact A tab retains its dirty dot while viewing B
    expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).not.toBeNull()

    // Switch back to Artifact A via DocumentTabs
    view.getByTestId(`doc-tab-${artA}`).click()

    await waitFor(() => {
      expect(view.queryByTestId(`draft-block-input-${blockA}`)).not.toBeNull()
    })
    expect((view.getByTestId(`draft-block-input-${blockA}`) as HTMLTextAreaElement).value).toBe(
      'unsaved edit in A',
    )
    expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).not.toBeNull()

    // A phone has no strip, so the list row carries the mark.
    expect(view.queryByTestId(`row-dirty-${artA}`)).toBeNull()
    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      expect(view.queryByTestId(`doc-tab-dirty-${artA}`)).toBeNull()
      expect(view.queryByTestId(`row-dirty-${artA}`)).not.toBeNull()
    } finally {
      await act(async () => { viewportWidth.value = width })
    }

    // Another screen unmounts this one. Coming back by the menu, whose address names no artifact,
    // opens the draft with the edit still in it, though the list starts with another artifact.
    view.unmount()
    const leave = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(leave)
    expect(leave.defaultPrevented).toBe(true)

    const back = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    await waitFor(() => {
      expect((back.queryByTestId(`draft-block-input-${blockA}`) as HTMLTextAreaElement | null)?.value).toBe(
        'unsaved edit in A',
      )
    })

    // Closing the editor and agreeing to discard leaves nothing to warn about.
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    fireEvent.click(back.getByRole('button', { name: '닫기' }))
    await waitFor(() => {
      expect(back.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
    })
    const leaveAgain = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(leaveAgain)
    expect(leaveAgain.defaultPrevented).toBe(false)

    // Closing the tab still needs a warning until the saved body has been read.
    fireEvent.click(back.getByTestId('artifact-open-draft-btn'))
    await waitFor(() => { expect(back.queryByTestId(`draft-block-input-${blockA}`)).not.toBeNull() })
    fireEvent.input(back.getByTestId(`draft-block-input-${blockA}`), { target: { value: 'saved while leaving' } })
    fireEvent.click(back.getByTestId('artifact-draft-save-btn'))
    await waitFor(() => {
      expect(fetchMock.mock.calls.some(([input]) => String(input).endsWith('/saves'))).toBe(true)
    })
    back.unmount()
    const leaveSaving = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(leaveSaving)
    expect(leaveSaving.defaultPrevented).toBe(true)
    heldSave.answer(jsonResponse({
      status: 'saved', target: committed.target, expected: 0, request: savedRequest,
      rev: committed.rev, blocks: committed.blocks, merged: [], next_request_id: committed.next_request_id,
    }))
    await waitFor(() => expect(artifactSaveInFlight(artA)).toBe(false))
    expect(unsavedArtifactEdits().get(artA)?.[blockA]?.text).toBe('saved while leaving')
    const notRead = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(notRead)
    expect(notRead.defaultPrevented).toBe(true)

    const again = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    const opened = await again.findByTestId(`draft-block-input-${blockA}`) as HTMLTextAreaElement
    await waitFor(() => expect(unsavedArtifactEdits().has(artA)).toBe(false))
    expect(opened.value).toBe(committed.content)
    expect(fetchMock.mock.calls.filter(([input]) => String(input).endsWith('/saves'))).toHaveLength(1)
    const leaveSaved = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(leaveSaved)
    expect(leaveSaved.defaultPrevented).toBe(false)
  })
})

describe('ArtifactsTab RBAC Zero-404 Matrix & Document Import to Draft', () => {
  it('reads published artifacts without requesting checks or drafts for worker and shared-source admin sessions', async () => {
    const mdId = `artifact-${'5'.repeat(32)}`
    resetRouterForTests(`/knowledge/artifacts/${mdId}?open_draft=1`)
    const sessions: readonly { readonly label: string; readonly session: AuthSession }[] = [
      {
        label: 'worker session',
        session: makeSignedInSession({ accountId: 'acct-worker', displayName: 'worker', role: 'worker' }),
      },
      {
        label: 'shared-source admin session',
        session: makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' }),
      },
    ]

    for (const entry of sessions) {
      resourceCache.clearAll()
      authSession.value = entry.session
      const requestedUrls: string[] = []
      vi.stubGlobal(
        'fetch',
        vi.fn<typeof globalThis.fetch>((input) => {
          const url = String(input)
          requestedUrls.push(url)
          if (isPublishedArtifactsListGqlUrl(url)) {
            return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
              artifacts: [makeArtifactSummary(mdId, 'Multi-Account Spec', 'markdown')],
              diagnostics: [],
            })))
          }
          if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === mdId) {
            return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
              artifact: makeArtifactSummary(mdId, 'Multi-Account Spec', 'markdown'),
              content: '# Multi-Account Spec\n\nRead-only view',
              revisions: [],
            })))
          }
          return Promise.resolve(new Response(null, { status: 404 }))
        }),
      )

      const view = render(html`
        <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
      `)

      await waitFor(() => {
        expect(view.container.textContent).toContain('Read-only view')
      })

      expect(requestedUrls.some((u) => u.includes('/published-artifact-checks') || graphqlOperation(u) === 'PublishedArtifactChecksQuery'), entry.label).toBe(false)
      expect(requestedUrls.some((u) => u.includes('/artifact-drafts')), entry.label).toBe(false)
      expect(view.queryByTestId('artifact-check-toggle'), entry.label).toBeNull()
      expect(view.queryByTestId('artifact-open-draft-btn'), entry.label).toBeNull()
      expect(view.queryByTestId('artifact-draft-editor'), entry.label).toBeNull()
      expect(view.queryByTestId('artifacts-import-btn'), entry.label).toBeNull()
      expect(view.getByRole('button', { name: '다운로드' }), entry.label).toBeDefined()
      view.unmount()
    }
    resetRouterForTests('/knowledge/artifacts')
  })

  it('fires zero artifact/check/draft fetches for player and signed-out sessions', async () => {
    const mdId = `artifact-${'6'.repeat(32)}`
    const restrictedSessions: readonly AuthSession[] = [
      makePlayerSession(),
      makeSignedOutSession(),
    ]

    for (const s of restrictedSessions) {
      resourceCache.clearAll()
      authSession.value = s
      const fetchMock = vi.fn<typeof globalThis.fetch>(() => Promise.resolve(new Response(null, { status: 404 })))
      vi.stubGlobal('fetch', fetchMock)

      const view = render(html`
        <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
      `)

      await waitFor(() => {
        expect(view.queryByTestId('artifacts-admin-locked')).not.toBeNull()
      })
      expect(fetchMock).not.toHaveBeenCalled()
      expect(view.queryByTestId('artifact-open-draft-btn')).toBeNull()
      expect(view.queryByTestId('artifacts-import-btn')).toBeNull()
      view.unmount()
    }
  })

  it('clears editingDraftIds immediately when admin capability drops to worker', async () => {
    const mdId = `artifact-${'7'.repeat(32)}`
    const blockId = '01950000-0000-7000-8000-000000000077'
    const genId = '01950000-0000-7000-8000-000000000078'

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (isPublishedArtifactsListGqlUrl(url)) {
          return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
            artifacts: [makeArtifactSummary(mdId, 'Editable Spec', 'markdown')],
            diagnostics: [],
          })))
        }
        if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === mdId) {
          return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
            artifact: makeArtifactSummary(mdId, 'Editable Spec', 'markdown'),
            content: 'Draft body',
            revisions: [],
          })))
        }
        if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
          return Promise.resolve(jsonResponse({
            data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
          }))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          return Promise.resolve(jsonResponse({
            mode: 'full',
            target: { artifact_id: mdId, generation: genId },
            base_publication: 1,
            base_sha256: 'a'.repeat(64),
            rev: 0,
            blocks: [
              {
                id: blockId,
                parent: null,
                body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Draft body' }] },
                rev: 0,
                edited_by: 'operator',
                edited_at: '2026-12-02T00:00:00Z',
              },
            ],
            content: 'Draft body',
            threads: [],
            exports: [],
            next_request_id: '01950000-0000-7000-8000-000000000079',
          }))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${mdId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.queryByTestId('artifact-open-draft-btn')).not.toBeNull()
    })
    fireEvent.click(view.getByTestId('artifact-open-draft-btn'))
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
    })

    // Downgrade session -> editingDraftIds cleared & ArtifactDraftEditor unmounted immediately
    authSession.value = makeSignedInSession({ accountId: 'acct-worker', displayName: 'worker', role: 'worker' })
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).toBeNull()
      expect(view.queryByTestId('artifact-open-draft-btn')).toBeNull()
    })
  })

  it('imports a document attachment into a new artifact and opens it directly in ArtifactDraftEditor', async () => {
    resetRouterForTests('/knowledge/artifacts')
    const srcAttId = `att_${'9'.repeat(64)}`
    const importedId = `artifact-${'8'.repeat(32)}`
    const blockId = '01950000-0000-7000-8000-000000000088'
    const genId = '01950000-0000-7000-8000-000000000089'
    const importRequests: Array<Record<string, unknown>> = []

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (isPublishedArtifactsListGqlUrl(url)) {
          // The list holds the imported artifact once the import has been asked for, as the server's does.
          const artifacts = importRequests.length > 0 ? [makeArtifactSummary(importedId, '가져온 설계서', 'markdown')] : []
          return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts, diagnostics: [] })))
        }
        if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
          return Promise.resolve(jsonResponse({
            data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
          }))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts/imports')) {
          importRequests.push(JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>)
          return Promise.resolve(
            jsonResponse(
              {
                status: 'imported', import_id: importRequests[0]!.import_id,
                source_attachment_id: srcAttId,
                source_format: 'docx',
                artifact: makeArtifactSummary(importedId, '가져온 설계서', 'markdown'),
                draft: {
                  mode: 'full',
                  target: { artifact_id: importedId, generation: genId },
                  base_publication: 1,
                  base_sha256: 'a'.repeat(64),
                  rev: 0,
                  blocks: [
                    {
                      id: blockId,
                      parent: null,
                      body: { kind: 'paragraph', text: [{ kind: 'text', text: 'Imported paragraph' }] },
                      rev: 0,
                      edited_by: 'operator',
                      edited_at: '2026-12-02T01:00:00Z',
                    },
                  ],
                  content: 'Imported paragraph',
                  threads: [],
                  exports: [],
                  next_request_id: '01950000-0000-7000-8000-00000000008a',
                },
              },
              201,
            ),
          )
        }
        if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === importedId) {
          return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
            artifact: makeArtifactSummary(importedId, '가져온 설계서', 'markdown'),
            content: 'Imported paragraph',
            revisions: [],
          })))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    const importBtn = await view.findByTestId('artifacts-import-btn')
    fireEvent.click(importBtn)

    const titleInput = await view.findByTestId('artifacts-import-title-input')
    const attInput = view.getByTestId('artifacts-import-attachment-input')
    fireEvent.input(titleInput, { target: { value: '가져온 설계서' } })
    fireEvent.input(attInput, { target: { value: srcAttId } })
    fireEvent.click(view.getByTestId('artifacts-import-submit-btn'))

    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).not.toBeNull()
      expect((view.getByTestId(`draft-block-input-${blockId}`) as HTMLTextAreaElement).value).toBe('Imported paragraph')
    })
    expect(importRequests).toEqual([{ attachment_id: srcAttId, title: '가져온 설계서', import_id: expect.any(String) }])
  })

  it('retries draft opening by published identity without another import request', async () => {
    resetRouterForTests('/knowledge/artifacts')
    const attachmentId = `att_${'5'.repeat(64)}`
    const artifactId = `artifact-${'5'.repeat(32)}`
    const artifact = makeArtifactSummary(artifactId, '이미 발행된 설계서', 'markdown')
    const imports = vi.fn((init: RequestInit) => jsonResponse({
      import_status: 'published', import_id: JSON.parse(String(init.body)).import_id,
      source_attachment_id: attachmentId, source_format: 'docx',
      error: 'Shared draft storage is unavailable.',
      code: 'draft_unavailable',
      artifact_id: artifactId,
      revision: artifact.revision,
      artifact,
    }, 503))
    const openDraft = vi.fn((_payload: unknown) => jsonResponse({ error: 'Draft still unavailable.' }, 503))
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      if (url.endsWith('/api/v1/artifact-drafts/imports') && init?.method === 'POST') return imports(init)
      if (url.endsWith('/api/v1/artifact-drafts') && init?.method === 'POST') {
        return openDraft(JSON.parse(String(init.body)))
      }
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: imports.mock.calls.length > 0 ? [artifact] : [], diagnostics: [] }))
      }
      if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
        return jsonResponse({
          data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
        })
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artifactId) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact, content: '설계서 본문', revisions: [] }))
      }
      return new Response(null, { status: 404 })
    }))

    const view = render(html`<${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByTestId('artifacts-import-btn'))
    fireEvent.input(await view.findByTestId('artifacts-import-attachment-input'), { target: { value: attachmentId } })
    fireEvent.click(view.getByTestId('artifacts-import-submit-btn'))

    await waitFor(() => expect(openDraft).toHaveBeenCalledWith(expect.objectContaining({
      artifact_id: artifactId,
      revision: artifact.revision,
    })))
    expect(view.queryByTestId('artifacts-import-panel')).toBeNull()
    expect(imports).toHaveBeenCalledTimes(1)
  })

  it('clears importedDraft seed on mount so switching tabs and returning reloads live server rev=1 instead of stale rev=0', async () => {
    resetRouterForTests('/knowledge/artifacts')
    const srcAttId = `att_${'c'.repeat(64)}`
    const importedId = `artifact-${'9'.repeat(32)}`
    const otherId = `artifact-${'1'.repeat(32)}`
    const blockId = '01950000-0000-7000-8000-000000000091'
    const genId = '01950000-0000-7000-8000-000000000092'
    let serverRev = 0
    let serverText = 'Imported initial rev0'
    let openDraftCalls = 0
    const artifactsList = [makeArtifactSummary(otherId, 'Other Spec', 'markdown')]

    const makeServerDraft = () => ({
      mode: 'full',
      target: { artifact_id: importedId, generation: genId },
      base_publication: 1,
      base_sha256: 'a'.repeat(64),
      rev: serverRev,
      blocks: [
        {
          id: blockId,
          parent: null,
          body: { kind: 'paragraph', text: [{ kind: 'text', text: serverText }] },
          rev: serverRev,
          edited_by: 'operator',
          edited_at: '2026-12-02T01:10:00Z',
        },
      ],
      content: serverText,
      threads: [],
      exports: [],
      next_request_id: '01950000-0000-7000-8000-000000000093',
    })

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof globalThis.fetch>((input, init) => {
        const url = String(input)
        const method = (init?.method ?? 'GET').toUpperCase()
        if (isPublishedArtifactsListGqlUrl(url)) {
          return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: artifactsList, diagnostics: [] })))
        }
        if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
          return Promise.resolve(jsonResponse({
            data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
          }))
        }
        if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === otherId) {
          return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
            artifact: makeArtifactSummary(otherId, 'Other Spec', 'markdown'),
            content: 'Other doc body',
            revisions: [],
          })))
        }
        if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === importedId) {
          return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
            artifact: makeArtifactSummary(importedId, 'Imported Tab Doc', 'markdown'),
            content: serverText,
            revisions: [],
          })))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts/imports')) {
          const summary = makeArtifactSummary(importedId, 'Imported Tab Doc', 'markdown')
          if (!artifactsList.some((a) => a.id === importedId)) {
            artifactsList.unshift(summary)
          }
          return Promise.resolve(
            jsonResponse(
              {
                status: 'imported', import_id: JSON.parse(String(init?.body)).import_id,
                source_attachment_id: srcAttId,
                source_format: 'docx',
                artifact: summary,
                draft: makeServerDraft(),
              },
              201,
            ),
          )
        }
        if (method === 'POST' && url.includes(`/api/v1/artifact-drafts/${importedId}/saves`)) {
          serverRev = 1
          serverText = 'Saved live rev1'
          return Promise.resolve(
            jsonResponse({
              status: 'saved',
              target: makeServerDraft().target, expected: 0, request: JSON.parse(String(init?.body)).request,
              rev: 1,
              blocks: makeServerDraft().blocks,
              merged: [],
              next_request_id: '01950000-0000-7000-8000-000000000094',
            }),
          )
        }
        if (method === 'GET' && url.includes(`/api/v1/artifact-drafts/${importedId}`)) {
          return Promise.resolve(jsonResponse(makeServerDraft()))
        }
        if (method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) {
          openDraftCalls += 1
          return Promise.resolve(jsonResponse(makeServerDraft()))
        }
        return Promise.resolve(new Response(null, { status: 404 }))
      }),
    )

    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${otherId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)

    await waitFor(() => {
      expect(view.container.textContent).toContain('Other doc body')
    })

    // 1. Import doc A inline -> opens immediately from one-shot seed
    fireEvent.click(view.getByTestId('artifacts-import-btn'))
    fireEvent.input(await view.findByTestId('artifacts-import-attachment-input'), {
      target: { value: srcAttId },
    })
    fireEvent.click(view.getByTestId('artifacts-import-submit-btn'))

    await waitFor(() => {
      expect((view.getByTestId(`draft-block-input-${blockId}`) as HTMLTextAreaElement).value).toBe('Imported initial rev0')
    })
    expect(openDraftCalls).toBe(0)

    // 2. Edit & save -> rev=1 on server
    fireEvent.input(view.getByTestId(`draft-block-input-${blockId}`), {
      target: { value: 'Saved live rev1' },
    })
    fireEvent.click(view.getByTestId('artifact-draft-save-btn'))
    await waitFor(() => {
      expect(serverRev).toBe(1)
      expect(view.getByTestId('artifact-draft-rev').textContent).toBe('draft rev 1')
    })

    // 3. Switch tab to Other Spec (unmounting doc A's editor), then switch back to doc A
    fireEvent.click(view.getByTestId(`doc-tab-${otherId}`))
    await waitFor(() => {
      expect(view.queryByTestId('artifact-draft-editor')).toBeNull()
    })
    fireEvent.click(view.getByTestId(`doc-tab-${importedId}`))

    // 4. Remounted editor MUST fetch live rev=1 from server, never stale rev=0 seed!
    await waitFor(() => {
      expect(openDraftCalls).toBe(1)
      expect((view.getByTestId(`draft-block-input-${blockId}`) as HTMLTextAreaElement).value).toBe('Saved live rev1')
    })
  })
})

describe('ArtifactsTab opened again', () => {
  it('shows the list it last read until the server answers, and the new list then', async () => {
    const older = `artifact-${'5'.repeat(32)}`
    const newer = `artifact-${'6'.repeat(32)}`
    const listing = (...artifacts: readonly unknown[]) =>
      jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts, diagnostics: [] }))
    let answer = Promise.resolve(listing(makeArtifactSummary(older, 'Weekly Report', 'markdown')))
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return answer.then((response) => response.clone())
      if (isPublishedArtifactDetailGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(older, 'Weekly Report', 'markdown'), content: 'Weekly body', revisions: [],
        })))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))
    const screen = () => html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `
    const rows = (container: HTMLElement) => [...container.querySelectorAll('.kn-row-btn')].map((row) => row.textContent)
    const first = render(screen())
    await waitFor(() => expect(first.container.textContent).toContain('Weekly body'))
    first.unmount()

    // Something was published while the tab was closed.
    resourceCache.invalidateTopic('published_artifacts')
    let publish!: (response: Response) => void
    answer = new Promise((resolve) => { publish = resolve })
    const again = render(screen())
    await act(settle)
    expect(rows(again.container)).toEqual([expect.stringContaining('Weekly Report')])
    expect(again.container.textContent).not.toContain('발행된 산출물이 없습니다')

    publish(listing(makeArtifactSummary(newer, 'Monthly Report', 'markdown'), makeArtifactSummary(older, 'Weekly Report', 'markdown')))
    await waitFor(() => expect(rows(again.container)).toHaveLength(2))
    expect(again.container.textContent).toContain('Weekly body')
  })
})

describe('ArtifactsTab while the server changes what is open', () => {
  it('reads an HTML artifact again though its link asked for the draft editor, which only Markdown has', async () => {
    const artId = `artifact-${'8'.repeat(32)}`
    let body = 'first body'
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [makeArtifactSummary(artId, 'Report')], diagnostics: [] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Report'), content: `<p>${body}</p>`, revisions: [],
        }))
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}?open_draft=1`)
    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    const frame = () => view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
    const shown = () => frame()?.getAttribute('srcdoc')
    await waitFor(() => expect(shown()).toContain('first body'))
    const first = frame()

    body = 'second body'
    act(() => rereadMountedViews())
    await waitFor(() => expect(shown()).toContain('second body'))
    // WebKit can keep the first page in a frame that is given another one.
    expect(frame()).not.toBe(first)
    resetRouterForTests('/knowledge/artifacts')
  })
})

describe('ArtifactsTab page that carries scripts', () => {
  const artId = `artifact-${'8'.repeat(32)}`
  let revision = 1
  const page = () => `<!DOCTYPE html><html><head><title>t</title></head><body><p>판 ${revision}</p><script>document.title = 'ran'</script></body></html>`

  async function open() {
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      const artifact = { ...makeArtifactSummary(artId, 'Moving', 'html_with_scripts'), revision }
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [artifact], diagnostics: [] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact, content: page(), revisions: [] }))
      }
      return new Response(null, { status: 404 })
    }))
    const view = render(html`
      <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
    `)
    const frame = () => view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
    await waitFor(() => expect(frame()?.getAttribute('srcdoc')).toContain(`판 ${revision}`))
    return { view, frame }
  }

  beforeEach(() => { revision = 1 })

  it('opens still, runs when the reader starts it, and stops for the next revision', async () => {
    const { view, frame } = await open()
    expect(frame()!.getAttribute('sandbox')).toBe('')

    fireEvent.click(view.getByRole('button', { name: '움직이기' }))
    expect(frame()!.getAttribute('sandbox')).toBe('allow-scripts')
    expect(frame()!.getAttribute('srcdoc')).toBeNull()

    // The same revision read again leaves the running page alone.
    const running = frame()
    act(() => rereadMountedViews())
    await act(settle)
    expect(frame()).toBe(running)

    revision = 2
    act(() => rereadMountedViews())
    await waitFor(() => expect(frame()?.getAttribute('srcdoc')).toContain('판 2'))
    expect(frame()!.getAttribute('sandbox')).toBe('')
    expect(view.getByRole('button', { name: '움직이기' })).toBeTruthy()
  })

  it('saves a file whose scripts are turned off before anything else is read', async () => {
    const saved: Blob[] = []
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn((blob: Blob) => { saved.push(blob); return 'blob:page' }),
      revokeObjectURL: vi.fn(),
    }))
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
    const { view } = await open()
    fireEvent.click(view.getByRole('button', { name: '다운로드' }))

    const file = new DOMParser().parseFromString(await saved[0]!.text(), 'text/html')
    const first = file.head.firstElementChild!
    expect(first.getAttribute('http-equiv')).toBe('Content-Security-Policy')
    expect(first.getAttribute('content')).toBe("script-src 'none'")
    expect(file.body.textContent).toContain('판 1')
  })

  it('is listed among the HTML artifacts', async () => {
    const { view } = await open()
    const filters = within(view.getByRole('group', { name: '산출물 형식 필터' }))
    const rows = () => view.container.querySelectorAll('.kn-row-btn').length
    await waitFor(() => expect(rows()).toBe(1))
    fireEvent.click(filters.getByRole('button', { name: 'Markdown' }))
    expect(rows()).toBe(0)
    fireEvent.click(filters.getByRole('button', { name: 'HTML' }))
    expect(rows()).toBe(1)
  })
})

describe('ArtifactsTab links that name a revision', () => {
  it('opens the revision a link names, and shows the refusal instead of the latest one for a value the server refuses', async () => {
    const artId = `artifact-${'7'.repeat(32)}`
    const seenUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      seenUrls.push(url)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [makeArtifactSummary(artId, 'Report', 'markdown')], diagnostics: [] })))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === artId) {
          const content = vars.revision === 2 ? 'second revision body' : 'latest body'
          return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ artifact: makeArtifactSummary(artId, 'Report', 'markdown'), content, revisions: [] })))
        }
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-member', displayName: 'member' })
    const documentUrls = () => seenUrls.filter((url) => isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId)
    const tab = () => html`<${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`

    resetRouterForTests(`/knowledge/artifacts/${artId}?revision=2`)
    const fixed = render(tab())
    await waitFor(() => expect(fixed.container.textContent).toContain('second revision body'))
    expect(documentUrls().filter((url) => parseGqlVariables(url).revision !== 2)).toEqual([])

    cleanup()
    resourceCache.clearAll()
    seenUrls.length = 0
    resetRouterForTests(`/knowledge/artifacts/${artId}?revision=newest`)
    const refused = render(tab())
    await waitFor(() => expect(refused.container.querySelector('[role="alert"]')).not.toBeNull())
    expect(refused.container.textContent).not.toContain('latest body')
    expect(documentUrls()).toEqual([])
    resetRouterForTests('/knowledge/artifacts')
  })
})

describe('ArtifactsTab external sharing', () => {
  const OLDER_SHA = 'a'.repeat(64)
  const NEWEST_SHA = 'b'.repeat(64)

  function revisionOf(artId: string, number: number, sha256: string) {
    return {
      ...makeArtifactSummary(artId, 'Report', 'markdown'),
      revision: number, body: { _blob: { sha256, bytes: 512 } },
    }
  }

  const documentOf = (
    artifact: ReturnType<typeof makeArtifactSummary>,
    content: string,
    revisions: unknown[],
    share = { shared: false, version: 0 },
  ) => ({
    artifact: { ...artifact, url: `/dashboard#/knowledge/artifacts/${artifact.id}` },
    content, revisions, shared: share.shared, share_version: share.version,
  })

  /** The reply to a share POST that the server applied. */
  function appliedShare(artId: string, sent: Record<string, unknown>, version: number) {
    const snapshot = { version, shared: sent.shared }
    return jsonResponse({
      id: artId,
      receipt: {
        operation_id: sent.operation_id, expected_version: sent.expected_version,
        expected_artifact_revision: sent.expected_artifact_revision,
        expected_artifact_sha256: sent.expected_artifact_sha256,
        publication_matches: true, requested: sent.shared, outcome: 'applied', snapshot,
      },
      current: snapshot,
      current_share_url: null,
    })
  }

  const tab = (entityId: string) => html`
    <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${entityId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
  `
  const pressed = (element: HTMLElement) => element.getAttribute('aria-pressed')

  it('turns sharing on for the newest revision while an older one is open, and shows the result', async () => {
    const artId = `artifact-${'7'.repeat(32)}`
    const older = revisionOf(artId, 1, OLDER_SHA)
    const newest = revisionOf(artId, 2, NEWEST_SHA)
    const server = { shared: false, version: 4 }
    const document = (selected: typeof older) => ({
      artifact: { ...selected, url: `/dashboard#/knowledge/artifacts/${artId}` },
      content: `revision ${selected.revision}`, revisions: [newest, older],
      shared: server.shared, share_version: server.version,
    })
    const posts: Record<string, unknown>[] = []
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [newest], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === artId && vars.revision === 1) {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(document(older)))
        }
        if (vars.artifactId === artId && typeof vars.expectedBasePath === 'string') {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...document(newest), workspaceMatched: true }))
        }
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      if (url.endsWith('/api/v1/published-artifact-shares')) {
        const sent = JSON.parse(String(init?.body)) as Record<string, unknown>
        posts.push(sent)
        server.shared = sent.shared as boolean
        server.version += 1
        return appliedShare(artId, sent, server.version)
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}?revision=1`)

    const view = render(tab(artId))
    fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle')))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(posts).toHaveLength(1)
    expect(posts[0]).toMatchObject({
      shared: true, expected_version: 4, expected_artifact_revision: 2, expected_artifact_sha256: NEWEST_SHA,
    })
    expect(view.queryByTestId('artifact-share-badge')).not.toBeNull()
    expect(view.container.textContent).toContain('revision 1') // the reader still reads the revision they opened
    expect(view.container.querySelector('.kn-detail-pad .kn-section-head .kn-row-meta')?.textContent).toContain('rev 1')
  })

  it.each([
    { shared: false, leaveTab: false, changedAgain: false },
    { shared: true, leaveTab: false, changedAgain: false },
    { shared: true, leaveTab: true, changedAgain: false },
    { shared: true, leaveTab: true, changedAgain: true },
  ])('keeps an unanswered change across navigation ($shared, $leaveTab, $changedAgain)', async ({ shared, leaveTab, changedAgain }) => {
    const artId = `artifact-${'9'.repeat(32)}`
    const older = revisionOf(artId, 1, OLDER_SHA)
    const newest = revisionOf(artId, 2, NEWEST_SHA)
    const server = { shared, version: 3, posts: 0 }
    let release = () => {}
    const hold = new Promise<void>((resolve) => { release = resolve })
    const document = (selected: typeof older) => ({
      artifact: { ...selected, url: `/dashboard#/knowledge/artifacts/${artId}` },
      content: `revision ${selected.revision}`, revisions: [newest, older],
      shared: server.shared, share_version: server.version,
    })
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [newest], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === artId && vars.revision === 1) {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(document(older)))
        }
        if (vars.artifactId === artId && vars.revision === 2) {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(document(newest)))
        }
        if (vars.artifactId === artId && typeof vars.expectedBasePath === 'string') {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...document(newest), workspaceMatched: true }))
        }
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      if (url.endsWith('/api/v1/published-artifact-shares')) {
        const sent = JSON.parse(String(init?.body)) as Record<string, unknown>
        server.posts += 1
        await hold
        if (!changedAgain) {
          server.shared = sent.shared as boolean
          server.version = 4
        }
        return appliedShare(artId, sent, 4)
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}?revision=1`)

    let view = render(tab(artId))
    fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle')))
    await waitFor(() => expect(server.posts).toBe(1))

    if (leaveTab) {
      view.unmount()
      if (changedAgain) {
        // The revoke reached the server, and somebody shared the document again
        // before this reader received the revoke reply.
        server.shared = true
        server.version = 5
      }
      resetRouterForTests(`/knowledge/artifacts/${artId}?revision=2`)
      view = render(tab(artId))
    } else {
      fireEvent.change(view.getByLabelText('리비전 선택'), { target: { value: '2' } })
    }
    await waitFor(() => expect(view.container.textContent).toContain('revision 2'))
    const toggle = view.getByTestId('artifact-share-toggle')
    expect(pressed(toggle)).toBe(String(shared))
    expect((toggle as HTMLButtonElement).disabled).toBe(true)
    if (shared) expect((view.getByTestId('artifact-share-copy') as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(toggle)
    expect(server.posts).toBe(1)
    release()

    const final = changedAgain || !shared
    await waitFor(() => {
      const ready = view.getByTestId('artifact-share-toggle') as HTMLButtonElement
      expect(ready.disabled).toBe(false)
      expect(pressed(ready)).toBe(String(final))
    })
    expect(view.queryByTestId('artifact-share-copy') !== null).toBe(final)
    expect(server.shared).toBe(final)
    expect(server.posts).toBe(1)
  })

  it.each([200, 503])('keeps revocation when an older read finishes after HTTP %s', async (status) => {
    if (status === 503) vi.spyOn(console, 'warn').mockImplementation(() => {})
    const id = `artifact-${'4'.repeat(32)}`
    const doc = revisionOf(id, 1, NEWEST_SHA)
    const before = { shared: true, version: 3 }
    let reads = 0
    let release = () => {}
    const hold = new Promise<void>((resolve) => { release = resolve })
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [doc] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const bound = typeof parseGqlVariables(url).expectedBasePath === 'string'
        if (!bound) reads += 1
        const late = !bound && reads === 2
        const after = !bound && reads > 2
        if (late) await hold
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          ...documentOf(doc, late ? 'updated content' : 'first content', [doc],
            after ? { shared: false, version: 4 } : before),
          share_url: after ? null : `https://reports.example.test/shared/artifacts/${id}`, workspaceMatched: bound,
        }))
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      if (url.endsWith('/api/v1/published-artifact-shares')) {
        const sent = JSON.parse(String(init?.body)) as Record<string, unknown>
        if (status === 503) return new Response(null, { status })
        return appliedShare(id, sent, before.version + 1)
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${id}`)
    const view = render(tab(id))
    await view.findByTestId('artifact-share-copy')
    act(() => rereadMountedViews())
    await waitFor(() => expect(reads).toBe(2))
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false'))
    expect(reads).toBe(status === 503 ? 3 : 2)
    release()
    await waitFor(() => expect(view.container.textContent).toContain('updated content'))
    expect(view.queryByTestId('artifact-share-copy')).toBeNull()
    expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false')
  })

  function expectReportRevision(container: HTMLElement, revision: number) {
    const list = within(container).getByRole('list', { name: '발행된 산출물 목록' })
    const report = within(list).getByRole('button', { name: /Report/ })
    expect(within(report).getByText(`r${revision}`)).toBeTruthy()
  }

  type PublicationStep = 'receipt' | 'draft' | 'document'

  function servePublication(held: PublicationStep | null, sameRevision = false) {
    const idA = `artifact-${'c'.repeat(32)}`
    const idB = `artifact-${'d'.repeat(32)}`
    const first = revisionOf(idA, 1, OLDER_SHA)
    const published = sameRevision ? first : revisionOf(idA, 2, NEWEST_SHA)
    const other = { ...revisionOf(idB, 1, OLDER_SHA), title: 'Private document' }
    const target = { artifact_id: idA, generation: '01950000-0000-7000-8000-0000000000f1' }
    const draft = (base: typeof first) => ({
      mode: 'full', target, base_publication: base.revision, base_sha256: base.body._blob.sha256,
      rev: 1, content: 'edit A', threads: [], exports: [],
      blocks: [{
        id: '01950000-0000-7000-8000-0000000000a1', parent: null, rev: 1,
        body: { kind: 'paragraph', text: [{ kind: 'text', text: 'edit A' }] },
        edited_by: 'operator', edited_at: '2026-12-01T00:00:00Z',
      }],
      next_request_id: '01950000-0000-7000-8000-0000000000e1',
    })
    let publishing = false
    let blocked = false
    let release = () => {}
    const wait = new Promise<void>(resolve => { release = resolve })
    let listReads = 0
    const pause = async (step: PublicationStep) => {
      if (publishing && held === step) {
        blocked = true
        await wait
      }
    }
    const readsOfB: unknown[] = []
    const publishedReads: unknown[] = []
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'PublishedArtifactChecksQuery') {
        return jsonResponse({ data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } } })
      }
      if (isPublishedArtifactsListGqlUrl(url)) {
        listReads += 1
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [publishing ? published : first, other], diagnostics: [],
        }))
      }
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === idB) {
          readsOfB.push(vars.revision)
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(other, 'body of B', [other])))
        }
        if (vars.artifactId === idA) {
          await pause('document')
          const item = publishing ? published : first
          if (publishing) publishedReads.push(vars.revision)
          const shared = held !== null || publishing
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
            ...documentOf(item, 'body of A', [item], { shared, version: shared ? 3 : 2 }),
            share_url: shared ? `https://example.org/shared/artifacts/${idA}` : null,
          }))
        }
      }
      if (init?.method === 'POST' && url.endsWith('/api/v1/artifact-drafts')) return jsonResponse(draft(first))
      if (url.endsWith(`/api/v1/artifact-drafts/${idA}/publications`)) {
        publishing = true
        await pause('receipt')
        return jsonResponse({
          status: 'published', already_current: sameRevision, artifact: published, draft_revision: 1,
          base_publication: published.revision, base_sha256: published.body._blob.sha256,
          rev: 1, target, next_request_id: '01950000-0000-7000-8000-0000000000e2',
        }, sameRevision ? 200 : 201)
      }
      if (url.includes(`/api/v1/artifact-drafts/${idA}`)) {
        await pause('draft')
        return jsonResponse(draft(published))
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${idA}${sameRevision ? '?revision=1' : ''}`)
    return { idA, idB, readsOfB, publishedReads, listReads: () => listReads, blocked: () => blocked, release }
  }

  it.each([false, true])('refreshes the visible publication after publishing (same revision: %s)', async same => {
    const { idA, publishedReads, listReads } = servePublication(null, same)
    const view = render(tab(idA))
    fireEvent.click(await view.findByTestId('artifact-open-draft-btn'))
    const publish = await view.findByTestId('artifact-draft-publish-btn')
    expect(view.queryByTestId('artifact-editor-share-notice')).toBeNull()
    fireEvent.click(publish)
    await view.findByTestId('artifact-editor-share-notice')
    expect(publishedReads).toEqual([same ? 1 : 2])
    expect(listReads()).toBe(2)
  })

  it.each(['receipt', 'draft', 'document'] as const)('shows the new revision in the list and keeps B private when A waits for its %s', async held => {
    const { idA, idB, readsOfB, blocked, release, listReads } = servePublication(held)
    const view = render(tab(idA))
    await waitFor(() => expectReportRevision(view.container, 1))
    fireEvent.click(await view.findByTestId('artifact-open-draft-btn'))
    fireEvent.click(await view.findByTestId('artifact-draft-publish-btn'))
    await waitFor(() => expect(blocked()).toBe(true))
    view.rerender(tab(idB))
    await waitFor(() => expect(view.container.textContent).toContain('body of B'))
    await act(async () => { release(); await settle() })
    expect(view.queryByTestId('artifact-share-copy')).toBeNull()
    expect(view.queryByTestId('artifact-editor-share-notice')).toBeNull()
    expect(view.container.textContent).toContain('body of B')
    expect(view.container.textContent).not.toContain('body of A')
    expect(readsOfB).not.toContain(2)
    await waitFor(() => expectReportRevision(view.container, 2))
    expect(listReads()).toBe(2)
  })

  it.each(['before', 'after'] as const)('refreshes the catalog when reopened %s confirmation', async timing => {
    const { idA, idB, blocked, release, listReads } = servePublication('receipt')
    const view = render(tab(idA))
    await waitFor(() => expectReportRevision(view.container, 1))
    fireEvent.click(await view.findByTestId('artifact-open-draft-btn'))
    fireEvent.click(await view.findByTestId('artifact-draft-publish-btn'))
    await waitFor(() => expect(blocked()).toBe(true))
    view.unmount()
    const confirm = () => act(async () => { release(); await settle() })
    if (timing === 'after') await confirm()
    const reopened = render(tab(idB))
    await waitFor(() => expect(reopened.container.textContent).toContain('body of B'))
    if (timing === 'before') {
      expectReportRevision(reopened.container, 1)
      await confirm()
    }
    await waitFor(() => expectReportRevision(reopened.container, 2))
    expect(listReads()).toBe(2)
    expect(reopened.container.textContent).toContain('body of B')
  })

  it('does not refresh the next session with a previous publication receipt', async () => {
    const { idA, idB, blocked, release, listReads } = servePublication('receipt')
    const view = render(tab(idA))
    fireEvent.click(await view.findByTestId('artifact-open-draft-btn'))
    fireEvent.click(await view.findByTestId('artifact-draft-publish-btn'))
    await waitFor(() => expect(blocked()).toBe(true))
    view.rerender(tab(idB))
    await waitFor(() => expect(view.container.textContent).toContain('body of B'))
    await act(async () => { bumpSessionEpoch(); await settle() })
    const before = listReads()
    await act(async () => { release(); await settle() })
    expect(listReads()).toBe(before)
    expect(view.container.textContent).toContain('body of B')
  })

  it('keeps the document now open when a re-read of the one the reader left comes back late', async () => {
    const idA = `artifact-${'5'.repeat(32)}`
    const idB = `artifact-${'6'.repeat(32)}`
    const older = revisionOf(idA, 1, OLDER_SHA)
    const newest = revisionOf(idA, 2, NEWEST_SHA)
    const summaryB = makeArtifactSummary(idB, 'Report B', 'markdown')
    let readsOfA = 0
    let release = () => {}
    const hold = new Promise<void>((resolve) => { release = resolve })
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [newest, summaryB], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === idA && typeof vars.expectedBasePath === 'string') {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...documentOf(newest, 'body of A', [newest, older]), workspaceMatched: true }))
        }
        if (vars.artifactId === idA) {
          readsOfA += 1
          // The first read happened before revision 2 was published. The second, after the click, is held back.
          if (readsOfA === 1) return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(older, 'body of A', [older])))
          await hold
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(newest, 'body of A', [newest, older])))
        }
        if (vars.artifactId === idB) {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(summaryB, 'body of B', [summaryB])))
        }
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${idA}`)

    const view = render(tab(idA))
    fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle'))) // a newer revision exists: nothing is sent
    await waitFor(() => expect(readsOfA).toBe(2))

    view.rerender(tab(idB))
    await waitFor(() => expect(view.container.textContent).toContain('body of B'))
    release()
    await settle()

    expect(view.container.textContent).toContain('body of B')
    expect(view.container.textContent).not.toContain('body of A')
  })

  it('does not read the document the reader left when a change made on it settles later', async () => {
    const idA = `artifact-${'3'.repeat(32)}`
    const idB = `artifact-${'2'.repeat(32)}`
    const onlyRevision = revisionOf(idA, 1, OLDER_SHA)
    const summaryB = makeArtifactSummary(idB, 'Report B', 'markdown')
    let readsOfA = 0
    let posts = 0
    let release = () => {}
    const hold = new Promise<void>((resolve) => { release = resolve })
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [onlyRevision, summaryB], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === idA && typeof vars.expectedBasePath === 'string') {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...documentOf(onlyRevision, 'body of A', [onlyRevision]), workspaceMatched: true }))
        }
        if (vars.artifactId === idA) {
          readsOfA += 1
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(onlyRevision, 'body of A', [onlyRevision])))
        }
        if (vars.artifactId === idB) {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(summaryB, 'body of B', [summaryB])))
        }
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      if (url.endsWith('/api/v1/published-artifact-shares')) {
        posts += 1
        await hold
        return appliedShare(idA, JSON.parse(String(init?.body)) as Record<string, unknown>, 1)
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${idA}`)

    const view = render(tab(idA))
    fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle')))
    await waitFor(() => expect(posts).toBe(1))

    view.rerender(tab(idB))
    await waitFor(() => expect(view.container.textContent).toContain('body of B'))
    const readsBefore = readsOfA
    release()
    await settle()

    expect(readsOfA).toBe(readsBefore)
    expect(view.container.textContent).toContain('body of B')
    expect(view.container.textContent).not.toContain('body of A')
    // What the change said about A is not B's.
    expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false')
    expect(view.queryByTestId('artifact-share-badge')).toBeNull()
  })

  it('keeps what the latest read of the document says when an earlier read comes back after it', async () => {
    const artId = `artifact-${'1'.repeat(32)}`
    const older = revisionOf(artId, 1, OLDER_SHA)
    const newest = revisionOf(artId, 2, NEWEST_SHA)
    let plainReads = 0
    let release = () => {}
    const hold = new Promise<void>((resolve) => { release = resolve })
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [newest], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === artId && typeof vars.expectedBasePath === 'string') {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({ ...documentOf(newest, 'fresh body', [newest, older]), workspaceMatched: true }))
        }
        if (vars.artifactId === artId) {
          plainReads += 1
          // 1: the look before revision 2 was published. 2: held back, and old. 3: answers at once, and new.
          if (plainReads === 1) return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(older, 'first body', [older])))
          if (plainReads === 2) {
            await hold
            return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(older, 'stale body', [older])))
          }
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(newest, 'fresh body', [newest, older])))
        }
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}`)

    const view = render(tab(artId))
    fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle'))) // a newer revision exists: the page reads (2)
    await waitFor(() => expect(plainReads).toBe(2))
    await waitFor(() => expect((view.getByTestId('artifact-share-toggle') as HTMLButtonElement).disabled).toBe(false))
    fireEvent.click(view.getByTestId('artifact-share-toggle')) // the page has not heard back yet: it reads again (3)
    await waitFor(() => expect(view.container.textContent).toContain('fresh body'))

    release()
    await settle()

    expect(view.container.textContent).toContain('fresh body')
    expect(view.container.textContent).not.toContain('stale body')
  })

  it('offers to turn sharing on only for a document whose body hash the page read', async () => {
    const artId = `artifact-${'e'.repeat(32)}`
    const withoutHash = { ...makeArtifactSummary(artId, 'Report', 'markdown'), body: { _blob: { sha256: '', bytes: 512 } } }
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [withoutHash], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope(documentOf(withoutHash, 'a body', [withoutHash])))
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}`)

    const view = render(tab(artId))
    const toggle = await waitFor(() => view.getByTestId('artifact-share-toggle')) as HTMLButtonElement

    expect(toggle.disabled).toBe(true)
  })

  it('does not hydrate the media of an HTML document again when sharing is turned on', async () => {
    const artId = `artifact-${'a'.repeat(32)}`
    const mediaPath = `/api/v1/media/${'d'.repeat(64)}`
    const only = { ...revisionOf(artId, 1, OLDER_SHA), format: 'html' as const }
    const content = `<!DOCTYPE html><html><body><img src="${mediaPath}" alt="Chart"></body></html>`
    const share = { shared: false, version: 0 }
    let mediaReads = 0
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [only], diagnostics: [] }))
      if (isPublishedArtifactDetailGqlUrl(url)) {
        const vars = parseGqlVariables(url)
        if (vars.artifactId === artId) {
          return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
            ...documentOf(only, content, [only], share),
            workspaceMatched: typeof vars.expectedBasePath === 'string',
          }))
        }
      }
      if (url.endsWith(mediaPath)) {
        mediaReads += 1
        return new Response(PNG_1X1, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      if (url.endsWith('/api/v1/published-artifact-shares')) {
        const sent = JSON.parse(String(init?.body)) as Record<string, unknown>
        share.shared = sent.shared as boolean
        share.version += 1
        return appliedShare(artId, sent, share.version)
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}`)

    const view = render(tab(artId))
    await waitFor(() => expect(view.container.querySelector('iframe.kn-artifact-frame')).not.toBeNull())
    expect(mediaReads).toBe(1)
    clearWorkspaceMediaCache() // so that a second hydration has to read the image again

    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    await settle()

    expect(mediaReads).toBe(1)
    expect(view.container.querySelector('iframe.kn-artifact-frame')).not.toBeNull()
  })

  describe('with the draft editor', () => {
    /** A server for one markdown artifact with one revision, whose share state the POSTs change. */
    function serveOne(artId: string, share: { shared: boolean; version: number }) {
      const only = revisionOf(artId, 1, OLDER_SHA)
      vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
        const url = String(input)
        if (isPublishedArtifactsListGqlUrl(url)) return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [only], diagnostics: [] }))
        if (isPublishedArtifactDetailGqlUrl(url)) {
          const vars = parseGqlVariables(url)
          if (vars.artifactId === artId) {
            return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
              ...documentOf(only, 'a body', [only], share),
              workspaceMatched: typeof vars.expectedBasePath === 'string',
            }))
          }
        }
        if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
        if (url.endsWith('/api/v1/published-artifact-shares')) {
          const sent = JSON.parse(String(init?.body)) as Record<string, unknown>
          share.shared = sent.shared as boolean
          share.version += 1
          return appliedShare(artId, sent, share.version)
        }
        return new Response(null, { status: 404 })
      }))
      resetRouterForTests(`/knowledge/artifacts/${artId}`)
    }

    const openDraftEditor = async (view: ReturnType<typeof render>) => {
      fireEvent.click(await waitFor(() => view.getByTestId('artifact-open-draft-btn')))
      await waitFor(() => expect(view.queryByTestId('artifact-share-toggle')).toBeNull())
    }

    it.each([
      ['on', { shared: false, version: 0 }, true],
      ['off', { shared: true, version: 3 }, false],
    ])('shows what the server holds when the editor is opened and closed after sharing was turned %s', async (_name, start, sharedAfter) => {
      const artId = `artifact-${(sharedAfter ? 'c' : 'd').repeat(32)}`
      serveOne(artId, { ...start })

      const view = render(tab(artId))
      fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle')))
      await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe(String(sharedAfter)))

      await openDraftEditor(view)
      fireEvent.click(await waitFor(() => view.getByText('읽기 보기로 돌아가기')))

      await waitFor(() => expect(view.queryByTestId('artifact-share-toggle')).not.toBeNull())
      expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe(String(sharedAfter))
      expect(view.queryByTestId('artifact-share-badge') !== null).toBe(sharedAfter)
      expect(view.queryByTestId('artifact-share-copy') !== null).toBe(sharedAfter)
    })

    it('says in the editor that publishing goes public at once while the artifact is shared', async () => {
      serveOne(`artifact-${'f'.repeat(32)}`, { shared: true, version: 3 })

      const view = render(tab(`artifact-${'f'.repeat(32)}`))
      await openDraftEditor(view)

      await waitFor(() => expect(view.queryByTestId('artifact-editor-share-notice')).not.toBeNull())
      expect(view.getByTestId('artifact-editor-share-notice').textContent).toContain('발행하면 새 버전이 로그인 없이 바로 공개됩니다')
    })

    it('says nothing about sharing in the editor once sharing was turned off, or when it never was on', async () => {
      const artId = `artifact-${'0'.repeat(32)}`
      serveOne(artId, { shared: true, version: 3 })

      const view = render(tab(artId))
      fireEvent.click(await waitFor(() => view.getByTestId('artifact-share-toggle')))
      await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false'))
      await openDraftEditor(view)
      await settle()
      expect(view.queryByTestId('artifact-editor-share-notice')).toBeNull()

      cleanup()
      const never = `artifact-${'9'.repeat(32)}`
      serveOne(never, { shared: false, version: 0 })
      const other = render(tab(never))
      await openDraftEditor(other)
      await settle()
      expect(other.queryByTestId('artifact-editor-share-notice')).toBeNull()
    })
  })

  it('shows an unknown share state, and not a private one, when the answer carries none', async () => {
    const artId = `artifact-${'4'.repeat(32)}`
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [makeArtifactSummary(artId, 'Report', 'markdown')], diagnostics: [] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        const env = makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Report', 'markdown'), content: 'a body', revisions: [],
          shared: true,
        })
        return jsonResponse({
          data: {
            publishedArtifact: {
              ...env.data.publishedArtifact,
              shareVersion: 'not a number',
            },
          },
        })
      }
      return new Response(null, { status: 404 })
    }))
    resetRouterForTests(`/knowledge/artifacts/${artId}`)

    const view = render(tab(artId))
    await waitFor(() => expect(view.queryByTestId('artifact-share-unknown')).not.toBeNull())
    expect(view.queryByTestId('artifact-share-recheck')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
  })

  it('offers a Worker no sharing toggle', async () => {
    const artId = `artifact-${'8'.repeat(32)}`
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input) => {
      const url = String(input)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return jsonResponse(makePublishedArtifactsListingGqlEnvelope({ artifacts: [makeArtifactSummary(artId, 'Report', 'markdown')], diagnostics: [] }))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Report', 'markdown'), content: 'shared body', revisions: [],
          shared: true, share_version: 1,
        }))
      }
      return new Response(null, { status: 404 })
    }))
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-member', displayName: 'member' })
    // The route outlives a render, and an earlier test may have left a revision on it.
    resetRouterForTests(`/knowledge/artifacts/${artId}`)

    const view = render(tab(artId))
    await waitFor(() => expect(view.queryByTestId('artifact-share-badge')).not.toBeNull())
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
  })
})

describe('ArtifactsTab HTML foundation preview and raw content preservation', () => {
  it('injects foundation styles and chart SVG in sandboxed preview, copies the raw bytes, downloads the preview, and makes no extra fetches', async () => {
    const artId = `artifact-${'f'.repeat(32)}`
    const rawHtml = [
      '<main class="masc-doc">',
      '<h1>지표 보고</h1>',
      '<figure data-masc-chart="column">',
      '<figcaption>지역별 실적</figcaption>',
      '<table><tr><th>항목</th><th>건수</th></tr><tr><td>서울</td><td>12</td></tr><tr><td>부산</td><td>8</td></tr></table>',
      '</figure>',
      '</main>',
    ].join('')

    const requestedUrls: string[] = []
    vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>((input) => {
      const url = String(input)
      requestedUrls.push(url)
      if (isPublishedArtifactsListGqlUrl(url)) {
        return Promise.resolve(jsonResponse(makePublishedArtifactsListingGqlEnvelope({
          artifacts: [makeArtifactSummary(artId, 'Foundation Report', 'html')],
          diagnostics: [],
        })))
      }
      if (isPublishedArtifactDetailGqlUrl(url) && parseGqlVariables(url).artifactId === artId) {
        return Promise.resolve(jsonResponse(makePublishedArtifactDocumentGqlEnvelope({
          artifact: makeArtifactSummary(artId, 'Foundation Report', 'html'),
          content: rawHtml,
          revisions: [],
        })))
      }
      if (graphqlOperation(url) === 'PublishedArtifactChecksQuery') {
        return Promise.resolve(jsonResponse({
          data: { publishedArtifactChecks: { __typename: 'ArtifactChecksListing', checks: [], diagnostics: [] } },
        }))
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    }))

    const writeText = vi.fn().mockResolvedValue(undefined)
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText },
    })

    const capturedBlobs: Blob[] = []
    const origCreateObjectURL = URL.createObjectURL
    const origRevokeObjectURL = URL.revokeObjectURL
    URL.createObjectURL = vi.fn((blob: Blob) => {
      capturedBlobs.push(blob)
      return 'blob:test-artifact'
    })
    URL.revokeObjectURL = vi.fn()
    const clickSpy = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    // The nonce the server put on this answer of the dashboard page.
    const nonceMeta = document.createElement('meta')
    nonceMeta.setAttribute('property', 'csp-nonce')
    nonceMeta.setAttribute('nonce', 'page-nonce')
    document.head.append(nonceMeta)

    try {
      const view = render(html`
        <${RoutedScreen} screen=${ArtifactsTab} subroute="artifacts" entityId=${artId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />
      `)

      let srcDoc = ''
      await waitFor(() => {
        const iframe = view.container.querySelector<HTMLIFrameElement>('iframe.kn-artifact-frame')
        expect(iframe).not.toBeNull()
        expect(iframe?.getAttribute('sandbox')).toBe('')
        srcDoc = iframe?.getAttribute('srcdoc') ?? iframe?.srcdoc ?? ''
        expect(srcDoc.startsWith('<!DOCTYPE html>\n')).toBe(true)
        expect(srcDoc).toContain('data-masc-artifact-foundation="v1" nonce="page-nonce"')
        expect(srcDoc).toContain('data-masc-chart-preview="column"')
      })

      // Only expected API endpoints were fetched (zero font/subresource fetches)
      expect(
        requestedUrls.every(
          url => {
            const operation = graphqlOperation(url)
            return url.startsWith('/graphql') &&
              (operation === 'PublishedArtifactsListQuery' ||
                operation === 'PublishedArtifactDetailQuery' ||
                operation === 'PublishedArtifactChecksQuery')
          },
        ),
      ).toBe(true)

      // Copy button preserves untouched raw HTML bytes
      fireEvent.click(view.getByRole('button', { name: '본문 복사' }))
      await waitFor(() => expect(writeText).toHaveBeenCalledWith(rawHtml))

      // Download button saves the page the preview shows, without the page's nonce
      fireEvent.click(view.getByRole('button', { name: '다운로드' }))
      expect(capturedBlobs.length).toBe(1)
      expect(await capturedBlobs[0]!.text()).toBe(srcDoc.replaceAll(' nonce="page-nonce"', ''))
    } finally {
      nonceMeta.remove()
      URL.createObjectURL = origCreateObjectURL
      URL.revokeObjectURL = origRevokeObjectURL
      clickSpy.mockRestore()
    }
  })
})
