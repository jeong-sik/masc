// @vitest-environment jsdom

import { html } from 'htm/preact'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ArtifactShareControl, artifactShareUrl, opensOnlyOnThisComputer } from './artifact-share'
import type { ArtifactRevisionRef, ArtifactShareState } from './types'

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

function documentBody(shared: boolean, version: number, latest: { number: number; sha256: string }) {
  const selected = revision(latest.number, latest.sha256)
  return {
    artifact: { ...selected, id: ID, url: `/dashboard/#/knowledge/artifacts/${ID}` },
    content: 'body', revisions: [selected], shared, share_version: version,
  }
}

/** A server that judges a share POST the way the real one does: by its expected version and revision. */
interface Server {
  readonly posts: Record<string, unknown>[]
  readonly csrfSent: (string | null)[]
  shared: boolean
  version: number
  latest: { number: number; sha256: string }
  /** The status of the reply to a share POST. Anything but 200 still applies the change: a reply lost on the way back. */
  postStatus: number
  /** Every read of the artifact fails. */
  failReads: boolean
  /** Runs when a share POST arrives, before the server judges it: another admin, or a publication, got in first. */
  beforePost: (() => void) | null
  /** Runs when the artifact is read for a change, the last read before the POST. */
  onBoundRead: (() => void) | null
  /** A share POST waits for this before it is answered. */
  hold: Promise<void> | null
}

function startServer(initial: Partial<Server> = {}): Server {
  const server: Server = {
    posts: [], csrfSent: [], shared: false, version: 0, latest: { number: 1, sha256: SHA }, postStatus: 200,
    failReads: false, beforePost: null, onBoundRead: null, hold: null, ...initial,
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
      server.beforePost?.()
      if (server.hold) await server.hold
      const publicationMatches = sent.expected_artifact_revision === server.latest.number
        && sent.expected_artifact_sha256 === server.latest.sha256
      const receipt = {
        operation_id: sent.operation_id, expected_version: sent.expected_version,
        expected_artifact_revision: sent.expected_artifact_revision,
        expected_artifact_sha256: sent.expected_artifact_sha256,
        publication_matches: publicationMatches, requested: sent.shared,
      }
      if (!publicationMatches || sent.expected_version !== server.version) {
        const snapshot = { version: server.version, shared: server.shared }
        return reply({ id: ID, receipt: { ...receipt, outcome: 'conflict', snapshot }, current: snapshot }, 409)
      }
      server.shared = sent.shared as boolean
      server.version += 1
      if (server.postStatus !== 200) return reply({ error: 'no' }, server.postStatus)
      const snapshot = { version: server.version, shared: server.shared }
      return reply({ id: ID, receipt: { ...receipt, outcome: 'applied', snapshot }, current: snapshot })
    }
    if (url.includes(`/api/v1/published-artifacts/${ID}`)) {
      if (server.failReads) return reply({ error: 'down' }, 500)
      if (url.includes('?expected_base_path=')) server.onBoundRead?.()
      return reply(documentBody(server.shared, server.version, server.latest), 200, { 'x-masc-workspace-read': 'matched-v1' })
    }
    return reply({}, 404)
  }))
  return server
}

function renderControl(options: {
  canManage?: boolean
  initial?: ArtifactShareState
  latestShown?: ArtifactRevisionRef | null
} = {}) {
  const onReread = vi.fn<(artifactId: string) => void>()
  const latestShown = options.latestShown === undefined ? { revision: 1, sha256: SHA } : options.latestShown
  const view = render(html`
    <${ArtifactShareControl}
      artifactId=${ID}
      latestShown=${latestShown}
      initial=${options.initial ?? { shared: false, version: 0 }}
      canManage=${options.canManage ?? true}
      onReread=${onReread}
    />
  `)
  return { view, onReread }
}

const pressed = (element: HTMLElement) => element.getAttribute('aria-pressed')
const toasts = () => shellToasts.value.map((toast) => toast.message)

beforeEach(() => {
  resourceCache.clearAll()
  resetShellStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  resourceCache.clearAll()
  resetShellStateForTests()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('ArtifactShareControl turning sharing on and off', () => {
  it('sends the version and revision the server holds, not the ones the control was given', async () => {
    const server = startServer({ version: 7 })
    const { view, onReread } = renderControl({ initial: { shared: false, version: 0 } })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(1)
    // The server refuses a change made with the session cookie unless this header comes with it.
    expect(server.csrfSent).toEqual(['csrf-test-token'])
    expect(server.posts[0]).toMatchObject({
      id: ID, shared: true, expected_version: 7, expected_artifact_revision: 1, expected_artifact_sha256: SHA,
      expected_workspace: { base_path: '/ws', masc_root: '/ws/.masc' },
    })
    expect(view.queryByTestId('artifact-share-copy')).not.toBeNull()
    expect(onReread).not.toHaveBeenCalled()
  })

  it('says in the notice and on the badge that versions published later are public at once', async () => {
    startServer()
    const { view } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(view.queryByTestId('artifact-share-badge')).not.toBeNull())
    expect(view.getByTestId('artifact-share-badge').textContent).toContain('새 버전도 바로 공개')
    expect(view.getByTestId('artifact-share-badge').getAttribute('title')).toContain('앞으로 올라오는 버전')
    expect(toasts().join('\n')).toContain('앞으로 올라오는 버전')
  })

  it('does not turn sharing on over a revision the page never showed', async () => {
    const server = startServer({ latest: { number: 2, sha256: NEWER_SHA } })
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(server.posts).toHaveLength(0)
    expect(toasts().join('\n')).toContain('새 버전이 올라와서 공유를 켜지 않았습니다')
  })

  it('does not turn sharing on when the revision number matches but the body is another one', async () => {
    const server = startServer({ latest: { number: 1, sha256: NEWER_SHA } })
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(server.posts).toHaveLength(0)
  })

  it('turns sharing off even when a newer revision exists', async () => {
    const server = startServer({ shared: true, version: 3, latest: { number: 2, sha256: NEWER_SHA } })
    const { view } = renderControl({ initial: { shared: true, version: 3 } })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false'))
    expect(server.posts[0]).toMatchObject({ shared: false, expected_version: 3, expected_artifact_revision: 2 })
  })

  it('turns sharing off for a document whose body hash the page does not know, and cannot turn it on', async () => {
    const server = startServer({ shared: true, version: 3 })
    const off = renderControl({ initial: { shared: true, version: 3 }, latestShown: null })
    expect((off.view.getByTestId('artifact-share-toggle') as HTMLButtonElement).disabled).toBe(false)
    fireEvent.click(off.view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(pressed(off.view.getByTestId('artifact-share-toggle'))).toBe('false'))
    expect(server.posts).toHaveLength(1)
    cleanup()

    const on = renderControl({ initial: { shared: false, version: 4 }, latestShown: null })
    expect((on.view.getByTestId('artifact-share-toggle') as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(on.view.getByTestId('artifact-share-toggle'))
    expect(server.posts).toHaveLength(1)
  })

  it('sends one request for two clicks that arrive before the page redraws', async () => {
    const server = startServer()
    const { view } = renderControl()
    const toggle = view.getByTestId('artifact-share-toggle')
    fireEvent.click(toggle)
    fireEvent.click(toggle)

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(1)
  })

  it('sends nothing when the server already holds the state asked for, and shows that state', async () => {
    const server = startServer({ shared: true, version: 3 })
    const { view } = renderControl({ initial: { shared: false, version: 0 } })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(0)
  })

  it('uses a new operation id and the version the last change left for each change', async () => {
    const server = startServer()
    const { view } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false'))

    expect(server.posts.map((post) => [post.shared, post.expected_version])).toEqual([[true, 0], [false, 1]])
    expect(server.posts[0]?.operation_id).not.toBe(server.posts[1]?.operation_id)
  })

  it('reads the state back after an uncertain change and sends nothing again', async () => {
    const server = startServer({ postStatus: 503 })
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(1)
    expect(onReread).not.toHaveBeenCalled()
  })
})

describe('ArtifactShareControl when the server answers differently than the page expected', () => {
  it('shows the state the server holds when another change got in first, and asks for a re-read', async () => {
    const server = startServer({ beforePost: null })
    server.beforePost = () => { server.version += 1 } // another admin changed it after our read
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false')
    expect(server.shared).toBe(false)
    expect(toasts()).toContain('다른 변경이 먼저 적용되어 요청을 적용하지 않았습니다.')
  })

  it('says a new version arrived when a revision was published between the read and the send', async () => {
    const server = startServer()
    server.beforePost = () => { server.latest = { number: 2, sha256: NEWER_SHA } }
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false')
    expect(server.shared).toBe(false)
    expect(toasts().join('\n')).toContain('새 버전이 올라와서 공유를 바꾸지 않았습니다')
  })

  it('asks the page to read the document again when the control is gone before the answer comes', async () => {
    let release = () => {}
    const server = startServer({ hold: new Promise<void>((resolve) => { release = resolve }) })
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.posts).toHaveLength(1))

    view.unmount() // the reader opened another revision while the change was on its way
    release()

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(server.shared).toBe(true)
  })

  it('sends nothing when the session that clicked is no longer the one signed in', async () => {
    const server = startServer()
    server.onBoundRead = () => { bumpSessionEpoch() } // another account signed in during the reads
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(server.csrfSent).toEqual([]))
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(server.posts).toHaveLength(0)
    expect(onReread).not.toHaveBeenCalled()
  })

  it('shows an unknown state when the server cannot be read, and reads it again on request', async () => {
    const server = startServer({ failReads: true })
    const { view } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(view.queryByTestId('artifact-share-unknown')).not.toBeNull())
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
    expect(server.posts).toHaveLength(0)

    server.failReads = false
    server.shared = true
    server.version = 3
    fireEvent.click(view.getByTestId('artifact-share-recheck'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(view.queryByTestId('artifact-share-unknown')).toBeNull()
  })

  it('starts unknown when the answer carried no readable share state', () => {
    startServer()
    const { view } = renderControl({ initial: 'unknown' })
    expect(view.queryByTestId('artifact-share-unknown')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-recheck')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
  })
})

describe('ArtifactShareControl for a reader who cannot manage', () => {
  it('gives a member the badge and link of a shared artifact but no toggle', () => {
    const { view } = renderControl({ canManage: false, initial: { shared: true, version: 1 } })
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
    expect(view.queryByTestId('artifact-share-badge')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-copy')).not.toBeNull()
  })
})

describe('the link', () => {
  afterEach(() => {
    Reflect.deleteProperty(window.navigator, 'clipboard')
  })

  it('points readers at the API path of the artifact', () => {
    expect(artifactShareUrl(ID, 'https://example.test')).toBe(`https://example.test/api/v1/published-artifacts/${ID}`)
  })

  it.each([
    ['localhost', true], ['127.0.0.1', true], ['[::1]', true], ['masc.localhost', true],
    ['masc.example', false], ['192.168.0.7', false], ['localhost.example', false],
  ])('knows whether %s opens only on the computer that copied it: %s', (hostname, only) => {
    expect(opensOnlyOnThisComputer(hostname)).toBe(only)
  })

  it('copies the link and warns that a localhost address does not open elsewhere', async () => {
    const writeText = vi.fn<(text: string) => Promise<void>>().mockResolvedValue(undefined)
    Object.defineProperty(window.navigator, 'clipboard', { configurable: true, value: { writeText } })
    const { view } = renderControl({ initial: { shared: true, version: 1 } })
    fireEvent.click(view.getByTestId('artifact-share-copy'))

    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1))
    expect(writeText.mock.calls[0]?.[0]).toBe(`${window.location.origin}/api/v1/published-artifacts/${ID}`)
    await waitFor(() => expect(toasts().join('\n')).toContain('이 컴퓨터에서만 열립니다'))
  })
})
