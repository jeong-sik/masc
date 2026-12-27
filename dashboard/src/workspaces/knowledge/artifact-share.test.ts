// @vitest-environment jsdom

import { html } from '../../lib/html'
import { useState } from 'react'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { activeWorkspaceId, authSession, bumpSessionEpoch, currentSessionEpoch, workspaceTargets } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isPublishedArtifactDetailGqlUrl,
  makePublishedArtifactDocumentGqlEnvelope,
  parseGqlVariables,
} from '../../test-support/published-artifacts-graphql'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { ArtifactShareControl, artifactShareUrl, changeArtifactShare, opensOnlyOnThisComputer } from './artifact-share'
import { shareSnapshot } from './artifact-share-state'
import type { ArtifactRevisionRef, ArtifactShareState } from './types'

const ID = `artifact-${'a'.repeat(32)}`
const READER_URL = `https://reports.example.test:9443/shared/artifacts/${ID}`
const SHA = 'b'.repeat(64)
const NEWER_SHA = 'c'.repeat(64)

function revision(number: number, sha256: string) {
  return {
    revision: number, title: 'Report', summary: '', format: 'markdown', author: 'sangsu',
    created_at: '2026-12-01T00:00:00Z', body: { _blob: { sha256 } }, task_id: null, goal_id: null,
  }
}

function documentBody(shared: boolean, version: number, latest: { number: number; sha256: string }, omitShare: boolean) {
  const selected = revision(latest.number, latest.sha256)
  return {
    artifact: { ...selected, id: ID, url: `/dashboard#/knowledge/artifacts/${ID}` },
    content: 'body', revisions: [selected],
    ...(omitShare ? {} : { shared, share_version: version }),
  }
}

/** A server that judges a share POST the way the real one does: by its expected version and revision. */
interface Server {
  readonly posts: Record<string, unknown>[]
  readonly csrfSent: (string | null)[]
  shared: boolean
  version: number
  reader: string | null
  latest: { number: number; sha256: string }
  /** The status of the reply to a share POST. Anything but 200 still applies the change: a reply lost on the way back. */
  postStatus: number
  /** Every read of the artifact fails. */
  failReads: boolean
  /** The document is read without any share state in it. */
  omitShare: boolean
  /** The URL of every read of the artifact, in order. */
  readonly reads: string[]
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
    reader: null, failReads: false, omitShare: false, reads: [], beforePost: null, onBoundRead: null, hold: null, ...initial,
  }
  vi.stubGlobal('fetch', vi.fn<typeof globalThis.fetch>(async (input, init) => {
    const url = String(input)
    const reply = (body: unknown, status = 200, headers: Record<string, string> = {}) =>
      new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', ...headers } })
    if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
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
        return reply({ id: ID, receipt: { ...receipt, outcome: 'conflict', snapshot },
          current: snapshot, current_share_url: server.shared ? server.reader : null }, 409)
      }
      server.shared = sent.shared as boolean
      server.version += 1
      if (server.postStatus !== 200) return reply({ error: 'no' }, server.postStatus)
      const snapshot = { version: server.version, shared: server.shared }
      return reply({ id: ID, receipt: { ...receipt, outcome: 'applied', snapshot },
        current: snapshot, current_share_url: server.shared ? server.reader : null })
    }
    if (isPublishedArtifactDetailGqlUrl(url)) {
      const vars = parseGqlVariables(url)
      if (vars.artifactId === ID) {
        server.reads.push(url)
        if (server.failReads) return reply({ error: 'down' }, 500)
        const isBound = typeof vars.expectedBasePath === 'string' && typeof vars.expectedMascRoot === 'string'
        if (isBound) server.onBoundRead?.()
        return reply(
          makePublishedArtifactDocumentGqlEnvelope({
            ...documentBody(server.shared, server.version, server.latest, server.omitShare),
            share_url: server.shared ? server.reader : null,
            workspaceMatched: isBound,
          }),
          200,
        )
      }
    }
    return reply({}, 404)
  }))
  return server
}

/** Keeps the share state the control reports and gives it back, as the page does. */
function ControlHost(props: {
  readonly initial: ArtifactShareState
  readonly latestShown: ArtifactRevisionRef | null
  readonly canManage: boolean
  readonly onShare: (artifactId: string, share: ArtifactShareState) => void
  readonly onReread: (artifactId: string) => void
}) {
  const [share, setShare] = useState(props.initial)
  const [busy, setBusy] = useState(false)
  return html`
    <${ArtifactShareControl}
      artifactId=${ID}
      latestShown=${props.latestShown}
      share=${share}
      busy=${busy}
      onBusy=${(_id: string, next: boolean) => setBusy(next)}
      canManage=${props.canManage}
      onShare=${(artifactId: string, next: ArtifactShareState) => { props.onShare(artifactId, next); setShare(next) }}
      onReread=${props.onReread}
    />
  `
}

function renderControl(options: {
  canManage?: boolean
  initial?: ArtifactShareState
  latestShown?: ArtifactRevisionRef | null
} = {}) {
  const onReread = vi.fn<(artifactId: string) => void>()
  const onShare = vi.fn<(artifactId: string, share: ArtifactShareState) => void>()
  const latestShown = options.latestShown === undefined ? { revision: 1, sha256: SHA } : options.latestShown
  const view = render(html`
    <${ControlHost}
      initial=${options.initial ?? { shared: false, version: 0 }}
      latestShown=${latestShown}
      canManage=${options.canManage ?? true}
      onShare=${onShare}
      onReread=${onReread}
    />
  `)
  return { view, onReread, onShare }
}

const pressed = (element: HTMLElement) => element.getAttribute('aria-pressed')
const toasts = () => shellToasts.value.map((toast) => toast.message)
/**
 * The control waits only on the stub, which answers from memory, so a few turns of the event loop run it to
 * its end. For a check that nothing happened and nothing on screen says it has finished.
 */
async function settle() {
  for (let turn = 0; turn < 5; turn += 1) await new Promise<void>((resolve) => setTimeout(resolve, 0))
}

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
    const { view, onReread, onShare } = renderControl({ initial: { shared: false, version: 0 } })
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
    expect(onShare).toHaveBeenCalledWith(ID, { shared: true, version: 8, reader: 'workspace' })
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
    expect(toasts()).toEqual(['새 버전이 올라와서 공유를 켜지 않았습니다. 다시 누르면 새 버전도 함께 공개됩니다.'])
  })

  it('does not turn sharing on when the body is the same but the revision number is newer', async () => {
    const server = startServer({ latest: { number: 2, sha256: SHA } })
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(server.posts).toHaveLength(0)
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
    const { view } = renderControl({ initial: { shared: true, version: 3, reader: 'workspace' } })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('false'))
    expect(server.posts[0]).toMatchObject({ shared: false, expected_version: 3, expected_artifact_revision: 2 })
  })

  it('turns sharing off for a document whose body hash the page does not know, and cannot turn it on', async () => {
    const server = startServer({ shared: true, version: 3 })
    const off = renderControl({ initial: { shared: true, version: 3, reader: 'workspace' }, latestShown: null })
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
    const { view, onShare } = renderControl({ initial: { shared: false, version: 0 } })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(0)
    expect(onShare).toHaveBeenCalledWith(ID, { shared: true, version: 3, reader: 'workspace' })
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
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {})
    const server = startServer({ postStatus: 503 })
    const { view, onReread, onShare } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true'))
    expect(server.posts).toHaveLength(1)
    expect(onReread).not.toHaveBeenCalled()
    expect(onShare).toHaveBeenLastCalledWith(ID, { shared: true, version: 1, reader: 'workspace' })
    // The reader is told what comes next, not the name of the request that failed. The name goes to the console.
    expect(toasts()).toEqual(['공유 변경 결과를 확인하지 못했습니다. 서버의 현재 상태를 다시 읽습니다.'])
    expect(warn).toHaveBeenCalledTimes(1)
    expect(String(warn.mock.calls[0]?.[1])).toContain('published-artifact-shares')
  })
})

describe('ArtifactShareControl when the server answers differently than the page expected', () => {
  it('shows the state the server holds when another change got in first, and asks for a re-read', async () => {
    const server = startServer({ beforePost: null })
    server.beforePost = () => { server.version += 1 } // another admin changed it after our read
    const { view, onReread, onShare } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(onShare).toHaveBeenCalledWith(ID, { shared: false, version: 1 })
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
    expect(toasts()).toEqual(['새 버전이 올라와서 공유를 켜지 않았습니다. 다시 누르면 새 버전도 함께 공개됩니다.'])
  })

  it('says a second press turns sharing off when a revision was published while it was being turned off', async () => {
    const server = startServer({ shared: true, version: 3 })
    server.beforePost = () => { server.latest = { number: 2, sha256: NEWER_SHA } }
    const { view, onReread } = renderControl({ initial: { shared: true, version: 3, reader: 'workspace' } })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(pressed(view.getByTestId('artifact-share-toggle'))).toBe('true')
    expect(server.shared).toBe(true)
    expect(toasts()).toEqual(['새 버전이 올라와서 공유를 끄지 않았습니다. 다시 누르면 끕니다.'])
  })

  it('asks the page to read the document again when the control is gone before the answer comes', async () => {
    let release = () => {}
    const server = startServer({ hold: new Promise<void>((resolve) => { release = resolve }) })
    const { view, onReread, onShare } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.posts).toHaveLength(1))

    view.unmount() // the reader opened another revision while the change was on its way
    release()

    await waitFor(() => expect(onReread).toHaveBeenCalledWith(ID))
    expect(server.shared).toBe(true)
    expect(onShare).toHaveBeenCalledWith(ID, { shared: true, version: 1, reader: 'workspace' })
  })

  it('sends nothing when the session that clicked is no longer the one signed in', async () => {
    const server = startServer()
    let boundReads = 0
    server.onBoundRead = () => { boundReads += 1; bumpSessionEpoch() } // another account signed in during the reads
    const { view, onShare, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    // The control is done when the button is not busy any more.
    await waitFor(() => expect(boundReads).toBe(1))
    await waitFor(() => expect(view.getByTestId('artifact-share-toggle').textContent).toContain('외부 공유 켜기'))
    expect(server.posts).toHaveLength(0)
    expect(toasts()).toEqual([])
    expect(onShare).not.toHaveBeenCalled()
    expect(onReread).not.toHaveBeenCalled()
  })

  it('tells nobody what the server answered when the session that clicked is gone before the answer comes', async () => {
    let release = () => {}
    const server = startServer({ hold: new Promise<void>((resolve) => { release = resolve }) })
    const { view, onShare, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.posts).toHaveLength(1))

    bumpSessionEpoch() // another account signed in while the change was on its way
    release()

    await waitFor(() => expect(view.getByTestId('artifact-share-toggle').textContent).toContain('외부 공유 켜기'))
    expect(toasts()).toEqual([])
    expect(onShare).not.toHaveBeenCalled()
    expect(onReread).not.toHaveBeenCalled()
  })

  it('shows nothing and reads nothing back when a change fails after the session that clicked is gone', async () => {
    vi.spyOn(console, 'warn').mockImplementation(() => {})
    let release = () => {}
    const server = startServer({ postStatus: 503, hold: new Promise<void>((resolve) => { release = resolve }) })
    const { view, onShare } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.posts).toHaveLength(1))
    const readsBefore = server.reads.length

    bumpSessionEpoch()
    release()

    await waitFor(() => expect(view.getByTestId('artifact-share-toggle').textContent).toContain('외부 공유 켜기'))
    expect(toasts()).toEqual([])
    expect(server.reads).toHaveLength(readsBefore)
    expect(onShare).not.toHaveBeenCalled()
  })

  it('does not ask the page to read again after it is gone when the session that clicked is gone too', async () => {
    let release = () => {}
    const server = startServer({ hold: new Promise<void>((resolve) => { release = resolve }) })
    const { view, onReread } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.posts).toHaveLength(1))

    view.unmount()
    bumpSessionEpoch()
    release()
    await settle()

    expect(onReread).not.toHaveBeenCalled()
  })

  it('sends nothing and says so when the server does not report the share state of the document', async () => {
    const server = startServer({ omitShare: true })
    const { view, onShare } = renderControl()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))

    await waitFor(() => expect(view.queryByTestId('artifact-share-unknown')).not.toBeNull())
    expect(server.posts).toHaveLength(0)
    expect(toasts()).toEqual(['서버가 이 문서의 공유 상태를 알려 주지 않았습니다.'])
    expect(onShare).toHaveBeenLastCalledWith(ID, 'unknown')
  })

  it('stays unknown when a second look finds no share state either', async () => {
    startServer({ omitShare: true })
    const { view, onShare } = renderControl({ initial: 'unknown' })
    fireEvent.click(view.getByTestId('artifact-share-recheck'))

    await waitFor(() => expect(onShare).toHaveBeenCalledWith(ID, 'unknown'))
    expect(view.queryByTestId('artifact-share-unknown')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
  })

  it('shows an unknown state when the server cannot be read, and reads it again on request', async () => {
    const server = startServer({ failReads: true })
    const { view, onShare } = renderControl()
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
    expect(onShare).toHaveBeenLastCalledWith(ID, { shared: true, version: 3, reader: 'workspace' })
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
    const { view } = renderControl({ canManage: false, initial: { shared: true, version: 1, reader: 'workspace' } })
    expect(view.queryByTestId('artifact-share-toggle')).toBeNull()
    expect(view.queryByTestId('artifact-share-badge')).not.toBeNull()
    expect(view.queryByTestId('artifact-share-copy')).not.toBeNull()
  })
})

describe('changeArtifactShare', () => {
  it('does not turn sharing on without the body hash of what the page showed', async () => {
    const server = startServer()
    await expect(changeArtifactShare(ID, null, true, currentSessionEpoch()))
      .rejects.toThrow('이 문서의 본문 해시를 읽지 못해 공유를 켜지 않았습니다.')
    expect(server.posts).toHaveLength(0)
  })
})

describe('the link', () => {
  function recordCopies() {
    const writeText = vi.fn<(text: string) => Promise<void>>().mockResolvedValue(undefined)
    Object.defineProperty(window.navigator, 'clipboard', { configurable: true, value: { writeText } })
    return writeText
  }

  afterEach(() => {
    Reflect.deleteProperty(window.navigator, 'clipboard')
  })

  it('points readers at the rendered artifact', () => {
    expect(artifactShareUrl(ID, 'https://example.test')).toBe(`https://example.test/shared/artifacts/${ID}`)
  })

  it.each(['applied', 'conflict', 'unchanged', 'recheck'])('uses the current public origin after %s', async (mode) => {
    const writeText = recordCopies()
    const server = startServer({ reader: READER_URL, shared: mode === 'unchanged' || mode === 'recheck' })
    if (mode === 'conflict') server.beforePost = () => { server.shared = true; server.version += 1 }
    const { view } = renderControl({ initial: mode === 'recheck' ? 'unknown' : { shared: false, version: 0 } })
    fireEvent.click(view.getByTestId(mode === 'recheck' ? 'artifact-share-recheck' : 'artifact-share-toggle'))
    const copy = await view.findByTestId('artifact-share-copy')
    fireEvent.click(copy)
    await waitFor(() => expect(writeText).toHaveBeenCalledWith(READER_URL))
    expect(server.posts).toHaveLength(mode === 'applied' || mode === 'conflict' ? 1 : 0)
    expect(writeText).toHaveBeenCalledTimes(1)
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toBe('공유 링크를 복사했습니다.'))
  })

  it.each([
    'unreadable address', 'file:///shared/artifacts/' + ID, 'https://example.test/dashboard',
    READER_URL + '?revision=1', READER_URL + '#other', READER_URL.replace(ID, `artifact-${'c'.repeat(32)}`),
  ])('keeps revoke available with an unusable address (%s)', async (address) => {
    const server = startServer({ shared: true, version: 2, reader: address })
    const { view } = renderControl({ initial: shareSnapshot(ID, true, 2, address) })
    expect(view.queryByTestId('artifact-share-copy')).toBeNull()
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.shared).toBe(false))
    expect(server.posts[0]).toMatchObject({ id: ID, expected_version: 2, shared: false })
  })

  it('does not copy the previous address while revoking', async () => {
    const writeText = recordCopies()
    let release = () => {}
    const server = startServer({ shared: true, version: 3, reader: READER_URL,
      hold: new Promise<void>((resolve) => { release = resolve }) })
    const { view } = renderControl({ initial: shareSnapshot(ID, true, 3, READER_URL) })
    fireEvent.click(view.getByTestId('artifact-share-toggle'))
    await waitFor(() => expect(server.posts).toHaveLength(1))
    fireEvent.click(view.getByTestId('artifact-share-copy'))
    release()
    await waitFor(() => expect(view.queryByTestId('artifact-share-copy')).toBeNull())
    expect(writeText).not.toHaveBeenCalled()
  })

  it('keeps the workspace prefix when the operator did not configure a public origin', async () => {
    const targets = workspaceTargets.peek()
    const writeText = recordCopies()
    try {
      workspaceTargets.value = [{ id: activeWorkspaceId.peek(), label: 'Reports', baseUrl: '/ws/alpha' }]
      const { view } = renderControl({ initial: shareSnapshot(ID, true, 1, null) })
      fireEvent.click(view.getByTestId('artifact-share-copy'))
      await waitFor(() => expect(writeText).toHaveBeenCalledWith(
        `${window.location.origin}/ws/alpha/shared/artifacts/${ID}`,
      ))
    } finally {
      workspaceTargets.value = targets
    }
  })

  it.each([
    ['localhost', true], ['127.0.0.1', true], ['127.0.0.2', true], ['[::1]', true], ['[::ffff:7f00:1]', true],
    ['masc.localhost', true],
    ['masc.example', false], ['192.168.0.7', false], ['localhost.example', false],
  ])('knows whether %s opens only on the computer that copied it: %s', (hostname, only) => {
    expect(opensOnlyOnThisComputer(hostname)).toBe(only)
  })

  it('copies the link and warns that a localhost address does not open elsewhere', async () => {
    const writeText = recordCopies()
    const { view } = renderControl({ initial: { shared: true, version: 1, reader: 'workspace' } })
    fireEvent.click(view.getByTestId('artifact-share-copy'))

    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1))
    expect(writeText.mock.calls[0]?.[0]).toBe(`${window.location.origin}/shared/artifacts/${ID}`)
    await waitFor(() => expect(toasts().join('\n')).toContain('이 컴퓨터에서만 열립니다'))
  })
})
