import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import { runFinished } from '../../test-support/keeper-run-frames'
import {
  isKeeperSandboxGqlUrl,
  keeperSandboxFoundGqlBody,
} from '../../test-support/sandboxes-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor, cleanup } from '@testing-library/react'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { resetObserverStateForTests } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { releaseAllViewStreams } from '../../core/view-stream-slot'
import type { WorkspaceInspectPayload } from '../types'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { ToolResultGallery } from './tool-result-gallery'
import { KeeperToolCallInspector } from './keeper-tool-call-inspector'
import {
  TOOL_RESULT_MAX_PAGES_PER_BURST,
  applyToolResultPage,
  copyTextToClipboard,
  formatByteSize,
  formatToolResultProgress,
} from './tool-result-state'
import type { KeeperRosterItem, KeeperToolCallEntry } from './types'

function makeRosterKeeper(overrides: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
  return {
    name: 'code-reviewer-sister',
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'claude-code',
    sandbox_profile: 'microvm',
    group: 'code',
    context_ratio: 0.42,
    context_tokens: 84_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 12,
    candle_balance_milli: '5000',
    portrait_equipment: null,
    chat_control_token: 'ctrl-tok-1',
    active_turn: null,
    ...overrides,
  }
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function setupAuth() {
  window.localStorage.clear()
  resetAuthStateForTests()
  resetObserverStateForTests()
  resourceCache.clearAll()
  authSession.value = makeSignedInSession({ role: 'admin' })
}

describe('Multi-Page /tool-result Continuation, Pretty-Printing & 409 Recovery', () => {
  beforeEach(setupAuth)
  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.restoreAllMocks()
  })

  it('sends offset & source_id on continuation and decodes full page metadata while remaining backward-compatible', async () => {
    const urls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      urls.push(url)
      const sp = new URL(url, 'http://localhost').searchParams
      const offset = Number(sp.get('offset') ?? '0')
      if (offset === 0) {
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          execution_id: 'exec-mp-1',
          state: 'page',
          source_id: 'a'.repeat(64),
          body_sha256: 'b'.repeat(64),
          recorded_bytes: 32,
          is_error: false,
          page: {
            ok: true,
            offset: 0,
            next_offset: 16,
            total_bytes: 32,
            eof: false,
            content: '{"summary":"ok",',
            encoding: 'utf-8',
          },
        })
      }
      return jsonResponse({
        keeper: 'code-reviewer-sister',
        execution_id: 'exec-mp-1',
        state: 'page',
        source_id: 'a'.repeat(64),
        body_sha256: 'b'.repeat(64),
        recorded_bytes: 32,
        is_error: false,
        page: {
          ok: true,
          offset: 16,
          next_offset: 32,
          total_bytes: 32,
          eof: true,
          content: '"items":[1,2,3]}',
          encoding: 'utf-8',
        },
      })
    }))

    // Backward-compatible 2-arg call (page 0)
    const p0 = await fetchKeeperToolResultApi('code-reviewer-sister', 'exec-mp-1')
    expect(p0.ok).toBe(true)
    if (!p0.ok || p0.value.state !== 'page') throw new Error('expected page 0')
    expect(p0.value.sourceId).toBe('a'.repeat(64))
    expect(p0.value.offset).toBe(0)
    expect(p0.value.nextOffset).toBe(16)
    expect(p0.value.eof).toBe(false)
    expect(p0.value.encoding).toBe('utf-8')
    expect(urls[0]).not.toContain('offset=')
    expect(urls[0]).not.toContain('source_id=')

    // Page 0 keeps raw incomplete JSON untouched without mangling
    const s0 = applyToolResultPage(undefined, p0.value)
    expect(s0.status).toBe('loaded')
    expect(s0.displayContent).toBe('{"summary":"ok",')
    expect(formatToolResultProgress(s0)).toBe('16 B / 32 B')

    // Continuation with offset + sourceId
    const p1 = await fetchKeeperToolResultApi(
      'code-reviewer-sister',
      'exec-mp-1',
      16_384,
      undefined,
      { offset: p0.value.nextOffset, sourceId: p0.value.sourceId },
    )
    expect(p1.ok).toBe(true)
    expect(urls[1]).toContain('offset=16')
    expect(urls[1]).toContain(`source_id=${'a'.repeat(64)}`)
    if (!p1.ok) throw new Error('expected page 1')

    // Once eof === true, accumulated raw JSON pretty-prints cleanly
    const s1 = applyToolResultPage(s0, p1.value, { append: true })
    expect(s1.eof).toBe(true)
    expect(s1.rawContent).toBe('{"summary":"ok","items":[1,2,3]}')
    expect(s1.displayContent).toBe(JSON.stringify({ summary: 'ok', items: [1, 2, 3] }, null, 2))
    expect(formatByteSize(14_540)).toBe('14.2 KB')
  })

  it('paginates eof:false pages in KeeperChatTab, supports bounded 끝까지 불러오기, height toggle, and recovers from 409 Conflict', async () => {
    const requestedToolUrls: string[] = []
    let execConflictAttempt = 0
    const srcA = '1'.repeat(64)
    const srcFresh = '2'.repeat(64)
    const srcBurst = '3'.repeat(64)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({
          messages: [
            {
              id: 'm-json',
              role: 'tool',
              content: '{"path":"big.json"}',
              ts: 100,
              tool_call_name: 'Read',
              execution_id: 'exec-json-2p',
            },
            {
              id: 'm-burst',
              role: 'tool',
              content: '{"path":"huge.log"}',
              ts: 101,
              tool_call_name: 'Read',
              execution_id: 'exec-burst-20p',
            },
            {
              id: 'm-conflict',
              role: 'tool',
              content: '{"path":"changing.txt"}',
              ts: 102,
              tool_call_name: 'Read',
              execution_id: 'exec-409',
            },
          ],
          has_more: false,
          next_cursor: null,
        })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      if (url.includes('/tool-result')) {
        requestedToolUrls.push(url)
        const sp = new URL(url, 'http://localhost').searchParams
        const execId = sp.get('execution_id')
        const offset = Number(sp.get('offset') ?? '0')
        const sourceId = sp.get('source_id')

        if (execId === 'exec-json-2p') {
          if (offset === 0) {
            const longPad = 'x'.repeat(700)
            return jsonResponse({
              keeper: 'code-reviewer-sister',
              execution_id: execId,
              state: 'page',
              source_id: srcA,
              recorded_bytes: 49_152,
              is_error: false,
              page: {
                ok: true,
                offset: 0,
                next_offset: 14_540,
                total_bytes: 49_152,
                eof: false,
                content: `{"pad":"${longPad}","nested":`,
                encoding: 'utf-8',
              },
            })
          }
          expect(offset).toBe(14_540)
          expect(sourceId).toBe(srcA)
          return jsonResponse({
            keeper: 'code-reviewer-sister',
            execution_id: execId,
            state: 'page',
            source_id: srcA,
            recorded_bytes: 49_152,
            is_error: false,
            page: {
              ok: true,
              offset: 14_540,
              next_offset: 49_152,
              total_bytes: 49_152,
              eof: true,
              content: '{"done":true}}',
              encoding: 'utf-8',
            },
          })
        }

        if (execId === 'exec-burst-20p') {
          const chunkSize = 1000
          const totalBytes = 20_000
          const nextOffset = Math.min(totalBytes, offset + chunkSize)
          const pageNum = Math.floor(offset / chunkSize)
          return jsonResponse({
            keeper: 'code-reviewer-sister',
            execution_id: execId,
            state: 'page',
            source_id: srcBurst,
            recorded_bytes: totalBytes,
            is_error: false,
            page: {
              ok: true,
              offset,
              next_offset: nextOffset,
              total_bytes: totalBytes,
              eof: nextOffset >= totalBytes,
              content: `[page-${pageNum}]`,
              encoding: 'utf-8',
            },
          })
        }

        if (execId === 'exec-409') {
          if (offset > 0) {
            return jsonResponse(
              { error: 'Original result source changed; retry this execution' },
              409,
            )
          }
          execConflictAttempt += 1
          if (execConflictAttempt === 1) {
            return jsonResponse({
              keeper: 'code-reviewer-sister',
              execution_id: execId,
              state: 'page',
              source_id: srcA,
              recorded_bytes: 20_000,
              is_error: false,
              page: {
                ok: true,
                offset: 0,
                next_offset: 10_000,
                total_bytes: 20_000,
                eof: false,
                content: 'stale-page-0-content',
                encoding: 'utf-8',
              },
            })
          }
          return jsonResponse({
            keeper: 'code-reviewer-sister',
            execution_id: execId,
            state: 'page',
            source_id: srcFresh,
            recorded_bytes: 16,
            is_error: false,
            page: {
              ok: true,
              offset: 0,
              next_offset: 16,
              total_bytes: 16,
              eof: true,
              content: 'fresh-full-body!',
              encoding: 'utf-8',
            },
          })
        }
      }
      return jsonResponse({})
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    // Open outer tool group
    await waitFor(() => {
      expect(container.querySelector('[data-testid="chat-tool-group"]')).not.toBeNull()
    })
    const groupDetails = container.querySelector('[data-testid="chat-tool-group"] details') as HTMLDetailsElement
    groupDetails.open = true
    fireEvent(groupDetails, new Event('toggle'))

    const cards = Array.from(container.querySelectorAll('[data-testid="chat-tool-card"]')) as HTMLDetailsElement[]
    expect(cards).toHaveLength(3)
    // A card's one-line preview reads the payload's fields, not its JSON.
    expect(cards.map((card) => card.querySelector('summary .kp-block-preview')?.textContent))
      .toEqual(['path big.json', 'path huge.log', 'path changing.txt'])

    // 1. Two-page JSON continuation + height toggle
    const jsonCard = cards[0]!
    jsonCard.open = true
    fireEvent(jsonCard, new Event('toggle'))

    await waitFor(() => {
      expect(jsonCard.textContent).toContain('14.2 KB / 48.0 KB')
      expect(jsonCard.textContent).toContain('더 불러오기 (+16KB)')
      expect(jsonCard.textContent).toContain('끝까지 불러오기')
    })

    // Toggle long-output height expansion
    const expandBtn = Array.from(jsonCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '전체 높이')!
    expect(expandBtn).toBeDefined()
    fireEvent.click(expandBtn)
    await waitFor(() => {
      expect(jsonCard.querySelector('.kp-block-pre--expanded')).not.toBeNull()
      expect(expandBtn.textContent?.trim()).toBe('축소')
    })

    // Click "더 불러오기 (+16KB)" -> appends page 1 and pretty-prints full JSON
    const loadMoreBtn = Array.from(jsonCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '더 불러오기 (+16KB)')!
    fireEvent.click(loadMoreBtn)

    await waitFor(() => {
      expect(jsonCard.textContent).toContain('"done": true')
      expect(jsonCard.querySelector('[data-testid="tool-result-pager"]')).toBeNull()
    })
    // Whole now, the result's bar says its size once, in the size badge: no
    // second chip repeats the stored original's bytes.
    const resultBar = Array.from(jsonCard.querySelectorAll<HTMLElement>('[data-testid="tool-section-bar"]')).at(-1)!
    expect(Array.from(resultBar.querySelectorAll('.kp-pill-row > .kp-pill'), (pill) => pill.getAttribute('data-testid')))
      .toEqual(['tool-section-meta'])

    // 2. Bounded "끝까지 불러오기" loop stops at TOOL_RESULT_MAX_PAGES_PER_BURST (16 pages per click)
    const burstCard = cards[1]!
    burstCard.open = true
    fireEvent(burstCard, new Event('toggle'))

    await waitFor(() => {
      expect(burstCard.textContent).toContain('[page-0]')
      expect(burstCard.textContent).toContain('끝까지 불러오기')
    })

    const loadAllBtn = Array.from(burstCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '끝까지 불러오기')!
    fireEvent.click(loadAllBtn)

    await waitFor(() => {
      expect(burstCard.textContent).toContain(`[page-${TOOL_RESULT_MAX_PAGES_PER_BURST}]`)
      expect(loadAllBtn.disabled).toBe(false)
    })
    const burstCalls = requestedToolUrls.filter((u) => u.includes('execution_id=exec-burst-20p'))
    // 1 initial page + 16 continuation pages = 17 requests (did NOT fetch pages 17..19 automatically)
    expect(burstCalls).toHaveLength(1 + TOOL_RESULT_MAX_PAGES_PER_BURST)
    expect(burstCard.textContent).not.toContain('[page-17]')

    // 3. 409 Conflict source-changed recovery
    const conflictCard = cards[2]!
    conflictCard.open = true
    fireEvent(conflictCard, new Event('toggle'))

    await waitFor(() => {
      expect(conflictCard.textContent).toContain('stale-page-0-content')
    })
    const conflictMoreBtn = Array.from(conflictCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '더 불러오기 (+16KB)')!
    fireEvent.click(conflictMoreBtn)

    await waitFor(() => {
      // Preserves loaded content while showing conflict recovery button
      expect(conflictCard.textContent).toContain('stale-page-0-content')
      expect(conflictCard.textContent).toContain('처음부터 다시 불러오기')
    })

    const reloadBtn = Array.from(conflictCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '처음부터 다시 불러오기')!
    fireEvent.click(reloadBtn)

    await waitFor(() => {
      expect(conflictCard.textContent).toContain('fresh-full-body!')
      expect(conflictCard.querySelector('[data-testid="tool-result-load-more-error"]')).toBeNull()
    })
  })
})

describe('A stored reference in the chat tool card', () => {
  const keeper = 'code-reviewer-sister'
  const tool = 'example_capture'
  const executionId = 'stored-frame'
  const digest = 'c'.repeat(64)
  const marker = `[masc:blob sha256=${digest} bytes=81920 mime=text/plain preview=""]`
  const recordedRoute = `/api/v1/keepers/${keeper}/tool-result`
  const artifactRoute = `/api/v1/keeper-tool-result-artifacts/${keeper}`
  const recorded = {
    keeper, execution_id: executionId, state: 'page', source_id: 'a'.repeat(64),
    recorded_bytes: marker.length, is_error: false, body_sha256: 'b'.repeat(64),
    page: {
      ok: true, sha256: 'b'.repeat(64), offset: 0, next_offset: marker.length, encoding: 'utf-8',
      total_bytes: marker.length, eof: true, content: marker,
    },
  }
  // The operator route names the artifact's digest as the source of its pages.
  const artifactPage = (offset: number, totalBytes: number, eof: boolean, content: string) => ({
    keeper, execution_id: executionId, state: 'page', source_id: digest, recorded_bytes: 81920,
    is_error: false, body_sha256: digest,
    page: {
      ok: true, sha256: digest, offset, next_offset: offset + content.length, encoding: 'utf-8',
      total_bytes: totalBytes, eof, content,
    },
  })

  // The recorded route answers the marker. `artifact` answers the operator
  // route that pages the stored original, by offset and source id.
  function server(
    artifact: (offset: string | null, sourceId: string | null) => Response | Promise<Response>,
  ) {
    const routes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return jsonResponse({
        messages: [{ id: 'frame', role: 'assistant', ts: 1, content: 'Done', blocks: [
          { t: 'trace', trace: [{ kind: 'tool', name: tool, execution_id: executionId, status: 'ok' }] },
        ] }],
        has_more: false, next_cursor: null,
      })
      if (url.includes('/chat/operations')) return jsonResponse({ operations: [] })
      if (url.includes('/tool-result')) {
        routes.push(url)
        return jsonResponse(recorded)
      }
      if (url.includes('/keeper-tool-result-artifacts/')) {
        routes.push(url)
        const params = new URL(url, 'http://localhost').searchParams
        return artifact(params.get('offset'), params.get('source_id'))
      }
      if (url.includes('/waiting-inventory')) return jsonResponse({ total_row_count: 0, oldest_age_seconds: null, rows: [] })
      return jsonResponse({})
    }))
    return routes
  }
  // What a request named: its path and query.
  function request(route: string) {
    const url = new URL(route, 'http://localhost')
    return { path: url.pathname, params: Object.fromEntries(url.searchParams) }
  }
  const sentPaths = (routes: readonly string[]) => routes.map((route) => request(route).path)

  async function openChat(item: KeeperRosterItem = makeRosterKeeper()) {
    const view = render(html`<${KeeperChatTab} keeper=${item} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
    card.open = true
    fireEvent(card, new Event('toggle'))
    return { view, card }
  }
  const shownText = (card: HTMLElement) => card.querySelector('.kp-block-pre')?.textContent

  beforeEach(setupAuth)
  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('distinguishes a stored response from the size of its marker in chat and tool details', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const routes = server(() => jsonResponse({
      keeper, execution_id: executionId, state: 'unavailable', reason: 'original_not_retained',
    }))
    const entry: KeeperToolCallEntry = {
      ts: 1, record_kind: 'tool_call', keeper, tool, duration_ms: 12, outcome: 'succeeded',
      execution_id: executionId, input: {}, output: 'inline preview',
    }
    const detail = render(html`<${KeeperToolCallInspector} keeperName=${keeper} ownership=${{ kind: 'operator' }} entry=${entry} />`)
    await detail.findByText(/저장 참조.*80\.0 KB/)
    expect(detail.getByTestId('tool-call-inspector-meta').textContent).not.toContain(formatByteSize(marker.length))
    expect(detail.getByRole('alert').textContent).toContain('저장소에 이 원본이 더 이상 없습니다.')
    detail.unmount()
    const { view: chat, card } = await openChat()
    await chat.findByText('저장 참조 · 80.0 KB')
    expect(shownText(card)).toBe(marker)
    expect(chat.getByTestId('tool-section-bar').textContent).not.toContain(formatByteSize(marker.length))
    expect(chat.getByRole('alert').textContent).toContain('저장소에 이 원본이 더 이상 없습니다.')
    // Both unavailable reasons are final: the card offers no retry.
    expect(chat.queryByTestId('tool-result-stored-retry')).toBeNull()
    expect(sentPaths(routes)).toEqual([recordedRoute, artifactRoute, recordedRoute, artifactRoute])
  })

  it('keeps the label and pages the stored original in chat', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const head = '{"threads":[{"id":"t1"},'
    const tail = '{"id":"t2"}]}'
    const totalBytes = head.length + tail.length
    let finish!: (response: Response) => void
    const held = new Promise<Response>((resolve) => { finish = resolve })
    const routes = server((offset) => offset === null
      ? jsonResponse(artifactPage(0, totalBytes, false, head))
      : held)
    const { view: chat, card } = await openChat()
    await waitFor(() => expect(shownText(card)).toBe(head))
    // The label names the stored size. The progress counts the original's pages.
    const progress = `${formatByteSize(head.length)} / ${formatByteSize(totalBytes)}`
    expect(chat.getByText('저장 참조 · 80.0 KB · 일부 표시')).toBeTruthy()
    expect(chat.getByTestId('tool-section-bar').textContent).toContain(progress)
    expect(chat.getByTestId('tool-result-pager').textContent).toContain(progress)

    fireEvent.click(chat.getByRole('button', { name: '더 불러오기 (+16KB)' }))
    await waitFor(() => expect(chat.getByTestId('tool-result-pager').textContent)
      .toContain(`불러오는 중… (${progress})`))
    finish(jsonResponse(artifactPage(head.length, totalBytes, true, tail)))
    await waitFor(() => expect(shownText(card)).toContain('"t2"'))
    expect(chat.queryByTestId('tool-result-pager')).toBeNull()
    expect(chat.getByText('저장 참조 · 80.0 KB')).toBeTruthy()
    expect(chat.queryByRole('alert')).toBeNull()
    // The first page is asked for by execution alone. A continuation adds the
    // offset and the source the operator route named.
    const page = { execution_id: executionId, max_bytes: '16384' }
    expect(routes.map(request)).toEqual([
      { path: recordedRoute, params: page },
      { path: artifactRoute, params: page },
      { path: artifactRoute, params: { ...page, offset: String(head.length), source_id: digest } },
    ])
  })

  // Each answer leaves the marker in the card and states why.
  async function keepsMarker(answer: () => Response, reason: string) {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const routes = server(answer)
    const { view: chat, card } = await openChat()
    await chat.findByText('저장 참조 · 80.0 KB')
    expect(shownText(card)).toBe(marker)
    expect(chat.getByRole('alert').textContent).toContain(reason)
    expect(chat.getByTestId('tool-section-bar').textContent).not.toContain(formatByteSize(marker.length))
    expect(chat.queryByTestId('tool-result-pager')).toBeNull()
    expect(sentPaths(routes)).toEqual([recordedRoute, artifactRoute])
  }

  it('keeps the marker and says so when the server answers a reference again', () => keepsMarker(
    () => jsonResponse(artifactPage(0, marker.length, true, marker)), '서버가 저장 참조를 풀지 못했습니다.'))

  it('keeps the marker and says so while the turn that owns the call is still open', () => keepsMarker(
    () => jsonResponse({ keeper, execution_id: executionId, state: 'pending' }),
    '이 호출이 속한 턴이 끝나면 저장된 원본을 읽을 수 있습니다.'))

  it('keeps the marker and says so when the operator route fails', () => keepsMarker(
    () => new Response('unreadable', { status: 500 }), '저장된 원본을 불러오지 못했습니다'))

  it('offers a retry when the stored original could not be read, and the retry reads it', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const original = 'the whole stored original'
    let attempts = 0
    const routes = server(() => {
      attempts += 1
      return attempts === 1
        ? new Response('unreadable', { status: 500 })
        : jsonResponse(artifactPage(0, original.length, true, original))
    })
    const { view: chat, card } = await openChat()
    await chat.findByText('저장 참조 · 80.0 KB')
    expect(shownText(card)).toBe(marker)
    const storedAlert = chat.getByRole('alert')
    const storedRetry = chat.getByTestId('tool-result-stored-retry')
    expect(storedAlert.textContent).toContain('저장된 원본을 불러오지 못했습니다')
    expect(storedAlert.querySelector('button')).toBeNull()
    expect(storedAlert.contains(storedRetry)).toBe(false)
    fireEvent.click(storedRetry)
    await waitFor(() => expect(shownText(card)).toBe(original))
    expect(chat.queryByRole('alert')).toBeNull()
    // The retry asks for the recorded page again and then for the artifact.
    expect(sentPaths(routes)).toEqual([recordedRoute, artifactRoute, recordedRoute, artifactRoute])
  })

  it('keeps the pages it has and says so when the original disappears during a continuation', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const head = 'the first page of the stored original'
    const totalBytes = head.length + 20
    const routes = server((offset) => offset === null
      ? jsonResponse(artifactPage(0, totalBytes, false, head))
      : jsonResponse({ keeper, execution_id: executionId, state: 'unavailable', reason: 'original_not_retained' }))
    const { view: chat, card } = await openChat()
    await waitFor(() => expect(shownText(card)).toBe(head))
    fireEvent.click(chat.getByRole('button', { name: '더 불러오기 (+16KB)' }))
    await waitFor(() => expect(chat.getByTestId('tool-result-load-more-error').textContent)
      .toContain('저장소에 이 원본이 더 이상 없습니다.'))
    const loadMoreErr = chat.getByTestId('tool-result-load-more-error')
    expect(loadMoreErr.getAttribute('role')).toBeNull()
    const loadMoreAlert = loadMoreErr.querySelector('[role="alert"]')
    const loadMoreRetry = loadMoreErr.querySelector('button')
    expect(loadMoreAlert).not.toBeNull()
    expect(loadMoreRetry).not.toBeNull()
    expect(loadMoreAlert?.contains(loadMoreRetry!)).toBe(false)
    // The page that was read stays, under the reference's label.
    expect(shownText(card)).toBe(head)
    expect(chat.getByText('저장 참조 · 80.0 KB · 일부 표시')).toBeTruthy()
    // The continuation was asked on the artifact route, from the offset and the source the first page named.
    expect(routes.map(request)).toEqual([
      { path: recordedRoute, params: { execution_id: executionId, max_bytes: '16384' } },
      { path: artifactRoute, params: { execution_id: executionId, max_bytes: '16384' } },
      { path: artifactRoute, params: { execution_id: executionId, max_bytes: '16384', offset: String(head.length), source_id: digest } },
    ])
  })

  it('asks only the recorded route without the permission to read the artifact', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', accountId: 'acct-owner' })
    const routes = server(() => jsonResponse(artifactPage(0, 81920, false, '{"threads":[}')))
    const { view: chat, card } = await openChat(
      makeRosterKeeper({ ownership: { kind: 'person', ownerAccountId: 'acct-owner' } }))
    await chat.findByText('저장 참조 · 80.0 KB')
    expect(shownText(card)).toBe(marker)
    expect(chat.queryByRole('alert')).toBeNull()
    expect(chat.queryByTestId('tool-result-pager')).toBeNull()
    expect(chat.getByTestId('tool-section-bar').textContent).not.toContain(formatByteSize(marker.length))
    expect(sentPaths(routes)).toEqual([recordedRoute])
  })
})

describe('Private native images in the original tool result', () => {
  const base64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
  const image = { sha256: '431ced6916a2a21a156e38701afe55bbd7f88969fbbfc56d7fe099d47f265460', bytes: 68, mime_type: 'image/png' }
  const executionId = 'native-frame'
  const content = '[MCP image: image/png, 68 bytes]'
  const tool = 'example_capture'
  const keeper = 'code-reviewer-sister'
  const page = {
    keeper, execution_id: executionId, state: 'page', source_id: 'a'.repeat(64),
    recorded_bytes: content.length, is_error: false, body_sha256: 'b'.repeat(64), mcp_images: [image],
    page: { ok: true, sha256: 'b'.repeat(64), offset: 0, next_offset: content.length, encoding: 'utf-8',
      total_bytes: content.length, eof: true, content },
  }
  const fetchImage = () => new Response(Uint8Array.from(atob(base64), c => c.charCodeAt(0)))
  function server(response: unknown, bytes: (signal?: AbortSignal | null) => Response | Promise<Response> = fetchImage,
    group?: 'turn' | 'activity' | 'inline') {
    const calls: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return jsonResponse({
        messages: group === 'inline' ? [
          { id: 'frame', role: 'assistant', ts: 1, content: 'Done', tool_calls: [
            { name: tool, execution_id: executionId, result: 'inline preview' },
          ] },
        ] : group === 'activity' ? [
          { id: 'frame', role: 'tool', ts: 1, tool_call_name: tool, execution_id: executionId, content: '{}' },
          { id: 'other', role: 'tool', ts: 2, tool_call_name: 'Read', content: '{}' },
        ] : [{ id: 'frame', role: 'assistant', ts: 1, content: 'Captured', blocks: [
          { t: 'trace', trace: [
            { kind: 'tool', name: tool, execution_id: executionId, status: 'ok', result: content },
            ...(group === 'turn' ? [{ kind: 'tool', name: 'Read', status: 'ok', result: 'done' }] : []),
          ] },
        ] }],
        has_more: false, next_cursor: null,
      })
      if (url.includes('/chat/operations')) return jsonResponse({ operations: [] })
      if (url.includes('/tool-result')) {
        calls.push('original')
        return jsonResponse(response)
      }
      if (url.includes('/artifact-bytes/')) {
        calls.push(url)
        expect(init?.credentials).toBe('same-origin')
        expect(init?.redirect).toBe('error')
        expect(init?.cache).toBe('no-store')
        return bytes(init?.signal)
      }
      return jsonResponse({})
    })
    return calls
  }

  function inspector() {
    const entry: KeeperToolCallEntry = {
      ts: 1, record_kind: 'tool_call', keeper, tool, duration_ms: 12, outcome: 'succeeded',
      execution_id: executionId, input: {}, output: content,
    }
    return render(html`<${KeeperToolCallInspector} keeperName=${keeper} ownership=${{ kind: 'operator' }} entry=${entry} />`)
  }

  beforeEach(() => {
    setupAuth()
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('URL', Object.assign(class extends URL {}, {
      createObjectURL: vi.fn(() => 'blob:verified-frame'),
      revokeObjectURL: vi.fn(),
    }))
  })
  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it.each(['inspector', 'chat', 'inline'])('preserves a recorded 64-bit number in the original in %s', async surface => {
    const writeText = vi.fn(async (_text: string) => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    const body = '{"items":[{"ticket":9223372036854775807,"note":"9223372036854775807","api_key":"[REDACTED]"}]}'
    const total = new TextEncoder().encode(body).length
    const calls = server({ ...page, mcp_images: undefined, recorded_bytes: total,
      mcp_view: { version: 1, schema_check: 'validated', content_digest: page.body_sha256, parts: [['structured', 0, total]] },
      page: { ...page.page, total_bytes: total, next_offset: total, content: body } },
    fetchImage, surface === 'inline' ? 'inline' : undefined)
    const view = surface === 'inspector' ? inspector()
      : render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    if (surface !== 'inspector') {
      const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
      card.open = true
      fireEvent(card, new Event('toggle'))
    }
    expect(await view.findByText('출력 스키마 일치')).toBeTruthy()
    const original = view.container.querySelector('.connector-original') as HTMLDetailsElement
    original.open = true
    fireEvent(original, new Event('toggle'))
    expect(original.textContent).toContain('"ticket": 9223372036854775807')
    expect(original.textContent).toContain('"note": "9223372036854775807"')
    expect(original.textContent).toContain('"api_key": "[REDACTED]"')
    expect(original.textContent).not.toContain('9223372036854776000')
    const btn = surface === 'inspector'
      ? original.querySelector('[data-testid="tool-call-inspector-output-view"] [data-testid="spv-copy-btn"]')
      : [...original.querySelectorAll('[data-testid="tool-section-bar"]')].filter(b => b.textContent.includes('Result'))
        .flatMap(b => [...b.querySelectorAll('button')]).find(btn => btn.textContent.trim() === '복사')
    expect(btn).toBeTruthy()
    fireEvent.click(btn!)
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1))
    const copied = writeText.mock.calls[0]![0]
    expect(copied).toContain('"ticket": 9223372036854775807')
    expect(copied).toContain('"note": "9223372036854775807"')
    expect(copied).toContain('"api_key": "[REDACTED]"')
    expect(calls).toEqual(['original'])
  })

  it.each(['inspector', 'chat', 'inline'])('renders a schema-bound table without opening its MCP app in %s', async surface => {
    const body = JSON.stringify({ items: [{ project: '여름', items: 3 }] })
    const total = new TextEncoder().encode(body).length
    const calls = server({ ...page, mcp_images: undefined, recorded_bytes: total,
      mcp_view: { version: 1, schema_check: 'validated', app_resource: 'ui://team/season',
        content_digest: page.body_sha256, parts: [['structured', 0, total]] },
      page: { ...page.page, total_bytes: total, next_offset: total, content: body } },
    fetchImage, surface === 'inline' ? 'inline' : undefined)
    const view = surface === 'inspector' ? inspector()
      : render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    if (surface !== 'inspector') {
      const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
      expect(calls).toEqual([])
      card.open = true
      fireEvent(card, new Event('toggle'))
    }
    expect(await view.findByText('여름')).toBeTruthy()
    expect(view.getByText('출력 스키마 일치')).toBeTruthy()
    expect(view.getByText('ui://team/season').closest('a, button, iframe')).toBeNull()
    expect(view.container.querySelector('iframe')).toBeNull()
    expect(view.container.querySelector('.connector-original')).toBeTruthy()
    expect(calls).toEqual(['original'])
  })

  it.each(['admin', 'worker'] as const)('opens a recorded screenshot for an unregistered tool on demand (%s)', async role => {
    authSession.value = makeSignedInSession({ role })
    const calls = server(page)
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
    expect(calls).toEqual([])
    card.open = true
    fireEvent(card, new Event('toggle'))
    if (role === 'worker') {
      expect(calls).toEqual([])
      expect(view.queryByRole('group', { name: '도구 이미지' })).toBeNull()
      return
    }
    fireEvent.click(await view.findByRole('button', { name: '이미지 1 크게 보기' }))
    await view.findByRole('dialog')
    fireEvent.keyDown(window, { key: 'r' })
    expect(await view.findByText('90°')).toBeTruthy()
    fireEvent.keyDown(document, { key: 'Escape' })
    expect(calls).toEqual(['original', '/api/v1/artifact-bytes/' + image.sha256])
    card.open = false
    fireEvent(card, new Event('toggle'))
    await waitFor(() => expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:verified-frame'))
  })

  it.each(['turn', 'activity'] as const)('releases images and aborts hidden reads on closing a %s group', async group => {
    let request: AbortSignal | undefined
    let first = true
    const calls = server(page, signal => {
      if (first) {
        first = false
        return fetchImage()
      }
      request = signal ?? undefined
      return new Promise((_resolve, reject) => {
        signal?.addEventListener('abort', () => reject(new Error('closed')))
      })
    }, group)
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const outer = group === 'turn'
      ? await view.findByTestId('chat-turn-tool-group') as HTMLDetailsElement
      : (await view.findByTestId('chat-tool-group')).querySelector('details')!
    const toggle = (el: HTMLDetailsElement, open: boolean) => {
      el.open = open
      fireEvent(el, new Event('toggle'))
    }
    toggle(outer, true)
    const card = (await view.findAllByTestId('chat-tool-card'))[0] as HTMLDetailsElement
    toggle(card, true)
    await view.findByRole('img', { name: '이미지 1' })
    toggle(outer, false)
    await waitFor(() => expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:verified-frame'))
    toggle(outer, true)
    await waitFor(() => expect(request?.aborted).toBe(false))
    toggle(outer, false)
    await waitFor(() => expect(request?.aborted).toBe(true))
    expect(calls.filter(path => path === 'original')).toHaveLength(1)
  })

  it('keeps the raw output readable on failed bytes and releases a successful retry when the session changes', async () => {
    let fail = true
    const calls = server(page, () => fail ? new Response('unavailable', { status: 404 }) : fetchImage())
    const view = inspector()
    const retry = await view.findByRole('button', { name: '다시 시도' })
    expect(view.getByTestId('tool-call-inspector-output').textContent).toContain(content)
    expect(URL.createObjectURL).not.toHaveBeenCalled()
    fail = false
    fireEvent.click(retry)
    expect(await view.findByRole('img', { name: '이미지 1' })).toBeTruthy()
    expect(calls.filter(path => path === 'original')).toHaveLength(1)
    sessionEpoch.value += 1
    await waitFor(() => expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:verified-frame'))
    expect(view.queryByRole('img', { name: '이미지 1' })).toBeNull()
  })

  const second = { sha256: '1e85ec81b9800b4c443d39caca0d0926089a3ac201120db1ceb45b93789480b8',
    bytes: 34, mime_type: 'image/gif' }
  const gifResponse = () => new Response(Uint8Array.from(
    atob('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=='), c => c.charCodeAt(0)))

  it('shows the second image while the first is pending and keeps the selection as the first arrives', async () => {
    let finish!: (response: Response) => void
    const first = new Promise<Response>(resolve => { finish = resolve })
    const next = [first, gifResponse()]
    vi.mocked(URL.createObjectURL).mockReturnValueOnce('blob:second')
    server({ ...page, mcp_images: [image, second] }, () => next.shift()!)
    const view = inspector()
    const thumb = await view.findByRole('button', { name: '이미지 2 크게 보기' })
    thumb.focus()
    fireEvent.click(thumb)
    const dialog = await view.findByRole('dialog')
    const selected = dialog.querySelector('img')
    expect(selected?.getAttribute('src')).toBe('blob:second')
    fireEvent.keyDown(window, { key: 'r' })
    fireEvent.keyDown(window, { key: '+' })
    expect(view.getByText('90°')).toBeTruthy()
    expect(view.getByText('150%')).toBeTruthy()
    finish(fetchImage())
    await view.findByText('2 / 2')
    expect(view.getByText('90°')).toBeTruthy()
    expect(view.getByText('150%')).toBeTruthy()
    expect(dialog.querySelector('img')).toBe(selected)
    fireEvent.keyDown(document, { key: 'Escape' })
    await waitFor(() => expect(document.activeElement).toBe(thumb))
  })

  it('retries only the missing image and keeps available previews open', async () => {
    vi.mocked(URL.createObjectURL).mockReturnValueOnce('blob:first')
    const next = [fetchImage(), new Response('expired', { status: 404 }), gifResponse()]
    const calls = server({ ...page, mcp_images: [image, second] }, () => next.shift()!)
    const view = inspector()
    const retry = await view.findByRole('button', { name: '다시 시도' })
    const original = view.getByRole('img', { name: '이미지 1' })
    fireEvent.click(retry)
    expect(await view.findByRole('img', { name: '이미지 2' })).toBeTruthy()
    expect(view.getByRole('img', { name: '이미지 1' })).toBe(original)
    expect(calls.filter(path => path.endsWith(image.sha256))).toHaveLength(1)
    expect(calls.filter(path => path.endsWith(second.sha256))).toHaveLength(2)
    expect(URL.revokeObjectURL).not.toHaveBeenCalled()
  })

  it('releases a distant timeline image only after the viewer closes and loads a new URL on return', async () => {
    const watchers = new Set<(inside: boolean) => void>()
    vi.stubGlobal('IntersectionObserver', class {
      constructor(private send: (items: object[]) => void) {}
      report = (inside: boolean) => this.send([{ isIntersecting: inside, boundingClientRect: { height: 120 } }])
      observe() { watchers.add(this.report) }
      disconnect() { watchers.delete(this.report) }
    })
    const move = (inside: boolean) => act(() => { for (const fn of watchers) fn(inside) })
    server(page)
    const view = render(html`<${ToolResultGallery} inTimeline=${true} gallery=${{
      keeper, executionId, sourceId: page.source_id, epoch: sessionEpoch.value, bodySha256: page.body_sha256,
      images: [{ sha256: image.sha256, bytes: image.bytes, mime: image.mime_type }],
    }} />`)
    move(true)
    fireEvent.click(await view.findByRole('button', { name: '이미지 1 크게 보기' }))
    await view.findByRole('dialog')
    move(false)
    expect(view.getByRole('dialog')).toBeTruthy()
    expect(URL.revokeObjectURL).not.toHaveBeenCalled()
    fireEvent.keyDown(document, { key: 'Escape' })
    await waitFor(() => expect(URL.revokeObjectURL).toHaveBeenCalledTimes(1))
    expect(view.queryByRole('button', { name: '이미지 1 크게 보기' })).toBeNull()
    move(true)
    await view.findByRole('button', { name: '이미지 1 크게 보기' })
    expect(URL.createObjectURL).toHaveBeenCalledTimes(2)
    view.unmount()
    expect(URL.revokeObjectURL).toHaveBeenCalledTimes(2)
  })

  it('aborts an outstanding image read when the inspector closes', async () => {
    let request: AbortSignal | null | undefined
    server(page, signal => {
      request = signal
      return new Promise((_resolve, reject) => {
        signal?.addEventListener('abort', () => reject(new Error('closed')))
      })
    })
    const view = inspector()
    await waitFor(() => expect(request?.aborted).toBe(false))
    view.unmount()
    expect(request?.aborted).toBe(true)
    expect(URL.createObjectURL).not.toHaveBeenCalled()
  })

  it('does not treat matching text or another execution’s metadata as an image', async () => {
    const calls = server({ ...page, execution_id: 'another', page: { ...page.page, content: 'wrong response' } })
    const view = inspector()
    await view.findByText(/원본 결과 조회 실패/)
    expect(view.getByTestId('tool-call-inspector-output').textContent).toContain(content)
    expect(view.queryByText('wrong response')).toBeNull()
    expect(calls).toEqual(['original'])
    expect(view.queryByRole('group', { name: '도구 이미지' })).toBeNull()
  })
})

describe('Streaming <details> Stability & Tools: full Bounded Auto-Hydration', () => {
  beforeEach(setupAuth)
  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.restoreAllMocks()
  })

  it.each([
    ['admin', 'tool'], ['admin', 'trace'], ['worker', 'tool'], ['worker', 'trace'],
  ] as const)('loads a historical connector card on demand for an authorized reader (%s, %s)', async (role, source) => {
    authSession.value = makeSignedInSession({ role })
    const tool = 'atlassian_getConfluencePage'
    const execution = 'confluence-read'
    const calls: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return jsonResponse({
        messages: source === 'tool'
          ? [{ id: 'read', role: 'tool', tool_call_name: tool, execution_id: execution,
              content: JSON.stringify({ pageId: '12', tool: 'sample', status: 'completed',
                result: { id: '9', title: 'Example', url: 'https://demo.atlassian.net/wiki/p/9' } }), ts: 100 }]
          : [{ id: 'read', role: 'assistant', ts: 100, content: 'Fetched', blocks: [
              { t: 'trace', trace: [{ kind: 'tool', name: tool, execution_id: execution, status: 'ok',
                args: { pageId: '12' }, result: '{"id":"12","title":"Clipped...' }] },
            ] }],
        has_more: false, next_cursor: null,
      })
      if (url.includes('/chat/operations')) return jsonResponse({ operations: [] })
      if (url.includes('/tool-result')) {
        calls.push(url)
        const content = JSON.stringify({ id: '12', title: 'Release plan', url: 'https://demo.atlassian.net/wiki/p/12' })
        return jsonResponse({
          keeper: 'code-reviewer-sister', execution_id: execution, state: 'page', source_id: '1'.repeat(64),
          recorded_bytes: content.length, is_error: false, page: { ok: true, offset: 0, next_offset: content.length,
            total_bytes: content.length, eof: true, content, encoding: 'utf-8' },
        })
      }
      return jsonResponse({})
    })
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
    expect(calls).toHaveLength(0)
    expect(card.open).toBe(false)
    expect(card.querySelector('.connector-results')).toBeNull()
    card.open = true
    fireEvent(card, new Event('toggle'))
    if (role === 'admin') {
      const link = await view.findByRole('link', { name: 'Release plan' })
      expect(link.getAttribute('href')).toBe('https://demo.atlassian.net/wiki/p/12')
      expect(calls).toHaveLength(1)
      fireEvent.click(view.getByText('입력과 결과 원문'))
      expect(card.textContent).toContain('pageId')
      expect(card.textContent).not.toContain('Clipped')
    } else {
      expect(calls).toHaveLength(0)
      expect(view.queryByRole('link', { name: 'Release plan' })).toBeNull()
    }
  })

  it.each(['admin', 'worker'] as const)('gates a historical screenshot gallery on authorized, complete output (%s)', async role => {
    authSession.value = makeSignedInSession({ role })
    const calls: string[] = []
    const data = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
    const content = JSON.stringify({ content: ['Page', 'Detail'].map(name =>
      ({ name, type: 'image', mimeType: 'image/png', data })) })
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return jsonResponse({
        messages: [{ id: 'shot', role: 'assistant', ts: 1, content: 'Captured', blocks: [
          { t: 'trace', trace: [{ kind: 'tool', name: 'playwright_browser_take_screenshot',
            execution_id: 'snap', status: 'ok', result: 'Preview' }] },
        ] }],
        has_more: false, next_cursor: null,
      })
      if (url.includes('/chat/operations')) return jsonResponse({ operations: [] })
      if (url.includes('/tool-result')) {
        calls.push(url)
        return jsonResponse({
          keeper: 'code-reviewer-sister', execution_id: 'snap', state: 'page', source_id: 'b'.repeat(64),
          recorded_bytes: content.length, is_error: false, page: { ok: true, offset: 0,
            next_offset: content.length, total_bytes: content.length, eof: true, content, encoding: 'utf-8' },
        })
      }
      return jsonResponse({})
    })
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
    expect(calls).toHaveLength(0)
    card.open = true
    fireEvent(card, new Event('toggle'))
    if (role === 'admin') {
      fireEvent.click(await view.findByRole('button', { name: 'Detail 크게 보기' }))
      await view.findByRole('dialog')
      expect(view.getByText('2 / 2')).toBeTruthy()
      fireEvent.keyDown(window, { key: 'ArrowLeft' })
      await view.findByText('1 / 2')
      fireEvent.keyDown(document, { key: 'Escape' })
      expect(calls).toHaveLength(1)
    } else {
      expect(calls).toHaveLength(0)
      expect(card.querySelector('.connector-gallery')).toBeNull()
    }
  })

  it('does not brand a JSON example in an assistant message as an authenticated service result', async () => {
    const example = { tool: 'atlassian_getConfluencePage', status: 'completed', result: {
      id: '12', title: 'Example', url: 'https://demo.atlassian.net/wiki/p/12',
    } }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      if (String(input).includes('/chat/history/page')) return jsonResponse({
        messages: [{ id: 'example', role: 'assistant', content: JSON.stringify(example), ts: 100 }],
        has_more: false, next_cursor: null,
      })
      return jsonResponse({ operations: [] })
    })
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
    card.open = true
    fireEvent(card, new Event('toggle'))
    expect(card.querySelector('.identity-mark')).toBeNull()
    expect(view.queryByRole('link', { name: 'Example' })).toBeNull()
  })

  it('never promotes inline structured labels before or instead of the execution page', async () => {
    const text = 'structuredContent: {"issues":[]}'
    const digest = 'c'.repeat(64)
    const requests: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return jsonResponse({
        messages: [{ id: 'direct', role: 'assistant', ts: 100, content: 'Read', tool_calls: [
          { name: 'github_search_issues', execution_id: 'actual', status: 'ok', result: text },
        ] }], has_more: false, next_cursor: null,
      })
      if (url.includes('/tool-result')) {
        requests.push(url)
        return jsonResponse({ keeper: 'code-reviewer-sister', execution_id: 'actual', state: 'page',
          recorded_bytes: text.length, source_id: 'e'.repeat(64), body_sha256: digest, is_error: false,
          mcp_view: { version: 1, content_digest: digest, schema_check: 'undeclared', parts: [], omitted: true },
          page: { ok: true, offset: 0, next_offset: text.length, total_bytes: text.length, encoding: 'utf-8',
            eof: true, content: text, sha256: digest } })
      }
      return jsonResponse({ operations: [] })
    })
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
    expect(card.open).toBe(false)
    expect(card.querySelector('.connector-results')).toBeNull()
    expect(requests).toEqual([])
    card.open = true
    fireEvent(card, new Event('toggle'))
    await waitFor(() => expect(requests).toHaveLength(1))
    await waitFor(() => expect(card.textContent).toContain('structuredContent:'))
    expect(card.querySelector('.connector-results')).toBeNull()
  })

  it('leaves failed and unrecognized connector results collapsed in summary mode', async () => {
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      if (String(input).includes('/chat/history/page')) return jsonResponse({
        messages: [{ id: 'recorded', role: 'assistant', ts: 100, content: 'Checked', tool_calls: [
          { name: 'atlassian_getConfluencePage', status: 'err', result: { id: '1', title: 'Partial' } },
          { name: 'github_list_issues', status: 'ok', result: 'See the stored attachment' },
        ] }], has_more: false, next_cursor: null,
      })
      return jsonResponse({ operations: [] })
    })
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const group = await view.findByTestId('chat-turn-tool-group') as HTMLDetailsElement
    expect(group.open).toBe(false)
    expect(group.querySelector('details[open]')).toBeNull()
    expect(group.querySelector('.connector-results')).toBeNull()
  })

  it.each(['summary', 'pending', 'late', 'image-pending', 'image-late'])('loads only live connector results when the turn finishes (%s)', async scenario => {
    const image = scenario.startsWith('image-')
    const mode = scenario.replace('image-', '')
    const requested: string[] = []
    let finish!: () => void
    let resolveEarly!: (response: Response) => void
    const early = new Promise<Response>(resolve => { resolveEarly = resolve })
    const stream = new ReadableStream<Uint8Array>({
      start(controller) {
        const masc = { toolStreamScope: 0, toolCallBlockIndex: 0 }
        const frames = [
          { type: 'TOOL_CALL_START', toolCallName: image ? 'example_capture' : 'github_search_issues', metadata: { masc } },
          { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_RESULT_READY', value: { ...masc, executionId: 'issues', isError: false } },
          { type: 'TOOL_CALL_START', toolCallName: 'Read', metadata: { masc: { ...masc, toolCallBlockIndex: 1 } } },
          { type: 'CUSTOM', name: 'masc.KEEPER_TOOL_RESULT_READY', value: { ...masc, toolCallBlockIndex: 1, executionId: 'read' } },
          { type: 'TEXT_MESSAGE_CONTENT', delta: 'Done' },
          runFinished(),
        ]
        const push = (rows: typeof frames) =>
          controller.enqueue(new TextEncoder().encode(rows.map(f => 'data: ' + JSON.stringify(f) + '\n\n').join('')))
        push(frames.slice(0, 2))
        finish = () => {
          push(frames.slice(2))
          controller.close()
        }
        if (mode === 'summary') finish()
      },
    })
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return jsonResponse({ messages: [], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return jsonResponse({ operations: [] })
      if (url.includes('/api/v1/keepers/chat/stream')) return new Response(stream, { headers: { 'Content-Type': 'text/event-stream' } })
      if (url.includes('/tool-result')) {
        const id = new URL(url, 'http://localhost').searchParams.get('execution_id')!
        requested.push(id)
        if (mode !== 'summary' && requested.length === 1) return early
        if (image) {
          const content = '[MCP image: image/png, 68 bytes]'
          const digest = '2'.repeat(64)
          return jsonResponse({
            keeper: 'code-reviewer-sister', execution_id: id, state: 'page', source_id: '9'.repeat(64),
            body_sha256: digest, recorded_bytes: content.length, is_error: false,
            mcp_images: [{ sha256: '3'.repeat(64), mime_type: 'image/png', bytes: 68 }],
            page: { ok: true, sha256: digest, offset: 0, next_offset: content.length,
              total_bytes: content.length, eof: true, content, encoding: 'utf-8' },
          })
        }
        const content = JSON.stringify({ items: [{ number: 75, title: 'Export stems', html_url: 'https://github.com/demo/repo/issues/75' }] })
        return jsonResponse({
          keeper: 'code-reviewer-sister', execution_id: id, state: 'page', source_id: '9'.repeat(64),
          recorded_bytes: content.length, is_error: false, page: { ok: true, offset: 0, next_offset: content.length,
            total_bytes: content.length, eof: true, content, encoding: 'utf-8' },
        })
      }
      return jsonResponse({})
    })
    const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL)
    fireEvent.input(input, { target: { value: 'Find issue' } })
    fireEvent.keyDown(input, { key: 'Enter' })
    const pending = () => jsonResponse({ keeper: 'code-reviewer-sister', execution_id: 'issues', state: 'pending' })
    if (mode !== 'summary') {
      const card = await view.findByTestId('chat-tool-card') as HTMLDetailsElement
      card.open = true
      fireEvent(card, new Event('toggle'))
      await waitFor(() => expect(requested).toHaveLength(1))
      if (mode === 'pending') {
        resolveEarly(pending())
        await view.findByText(/결과 준비 대기/)
      }
      finish()
      if (mode === 'late') {
        await waitFor(() => expect(requested).toHaveLength(2))
        resolveEarly(pending())
      }
    }
    const result = image
      ? await view.findByRole('group', { name: '도구 이미지' })
      : await view.findByRole('link', { name: '#75 · Export stems' })
    expect(result.closest('details')?.open).toBe(true)
    expect(requested).toEqual(mode === 'summary' ? ['issues'] : ['issues', 'issues'])
  })

  it('keeps an already-opened tool card open across TOOL_CALL_ADMITTED, TOOL_CALL_ARGS, TOOL_CALL_END, KEEPER_TOOL_RESULT_READY, and multi-tool grouping, and auto-fetches /tool-result live', async () => {
    const encoder = new TextEncoder()
    let streamController: ReadableStreamDefaultController<Uint8Array> | null = null
    const pushFrame = (frame: Record<string, unknown>) => {
      streamController!.enqueue(encoder.encode(`data: ${JSON.stringify(frame)}\n\n`))
    }

    const toolResultCalls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({ messages: [], has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const body = new ReadableStream<Uint8Array>({
          start(controller) {
            streamController = controller
          },
        })
        return new Response(body, {
          status: 200,
          headers: { 'Content-Type': 'text/event-stream' },
        })
      }
      if (url.includes('/tool-result')) {
        toolResultCalls.push(url)
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          execution_id: 'exec-live-open-1',
          state: 'page',
          source_id: '9'.repeat(64),
          recorded_bytes: 28,
          is_error: false,
          page: {
            ok: true,
            offset: 0,
            next_offset: 28,
            total_bytes: 28,
            eof: true,
            content: 'live hydrated tool stdout ok',
            encoding: 'utf-8',
          },
        })
      }
      return jsonResponse({})
    }))

    const { container, getByLabelText } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    const input = getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'Run command' } })
    fireEvent.keyDown(input, { key: 'Enter' })

    await waitFor(() => {
      expect(streamController).not.toBeNull()
    })

    // Emit TOOL_CALL_START without id or executionId (exact condition that previously remounted <details>)
    pushFrame({ type: 'TOOL_CALL_START', toolCallName: 'Execute', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="chat-tool-card"]')).not.toBeNull()
    })

    // User opens the live tool card mid-stream
    const cardBefore = container.querySelector('[data-testid="chat-tool-card"]') as HTMLDetailsElement
    cardBefore.open = true
    fireEvent(cardBefore, new Event('toggle'))
    expect(cardBefore.open).toBe(true)

    // Stream ADMITTED (adds id), ARGS, END, RESULT_READY (adds executionId)
    pushFrame({
      type: 'CUSTOM',
      name: 'masc.KEEPER_TOOL_CALL_ADMITTED',
      value: { toolStreamScope: 0, toolCallBlockIndex: 0, toolCallId: 'call_late_id', toolCallName: 'Execute' },
    })
    pushFrame({
      type: 'TOOL_CALL_ARGS',
      delta: '{"command":"git diff --stat"}',
      metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } },
    })
    pushFrame({ type: 'TOOL_CALL_END', metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 0 } } })
    pushFrame({
      type: 'CUSTOM',
      name: 'masc.KEEPER_TOOL_RESULT_READY',
      value: { toolStreamScope: 0, toolCallBlockIndex: 0, executionId: 'exec-live-open-1' },
    })

    // Same <details> node stayed mounted, stayed open, AND auto-hydrated /tool-result immediately!
    await waitFor(() => {
      expect(cardBefore.isConnected).toBe(true)
      expect(cardBefore.open).toBe(true)
      expect(cardBefore.textContent).toContain('git diff --stat')
      expect(cardBefore.textContent).toContain('live hydrated tool stdout ok')
    })
    expect(toolResultCalls.filter((u) => u.includes('execution_id=exec-live-open-1'))).toHaveLength(1)

    // A single chunk can start and settle the second tool before rendering.
    // The group and the first tool card must still stay open after the turn.
    streamController!.enqueue(encoder.encode([
      {
        type: 'TOOL_CALL_START',
        toolCallName: 'Grep',
        metadata: { masc: { toolStreamScope: 0, toolCallBlockIndex: 1 } },
      },
      {
        type: 'CUSTOM',
        name: 'masc.KEEPER_TOOL_RESULT_READY',
        value: { toolStreamScope: 0, toolCallBlockIndex: 1, executionId: 'exec-live-open-2' },
      },
      { type: 'TEXT_MESSAGE_CONTENT', delta: 'Finished check.' },
      runFinished(),
    ].map((frame) => `data: ${JSON.stringify(frame)}\n\n`).join('')))
    streamController!.close()

    await waitFor(() => {
      const turnGroup = container.querySelector('[data-testid="chat-turn-tool-group"]') as HTMLDetailsElement
      expect(turnGroup).not.toBeNull()
      expect(turnGroup.open).toBe(true)
      const cardsAfter = Array.from(turnGroup.querySelectorAll('[data-testid="chat-tool-card"]')) as HTMLDetailsElement[]
      expect(cardsAfter).toHaveLength(2)
      expect(cardsAfter[0]!.open).toBe(true)
      expect(cardsAfter[0]!.textContent).toContain('live hydrated tool stdout ok')
      expect(cardsAfter[1]!.open).toBe(false)
    })
  })

  it('auto-hydrates only the latest 8 visible cards when switching to Tools: full (bounded, no fetch storm)', async () => {
    const requestedExecIds: string[] = []
    const messages = Array.from({ length: 12 }, (_, idx) => {
      const n = String(idx + 1).padStart(2, '0')
      return {
        id: `tool-row-${n}`,
        role: 'tool',
        content: JSON.stringify({ step: idx + 1 }),
        ts: 1000 + idx,
        tool_call_name: 'Read',
        execution_id: `exec-full-${n}`,
      }
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      if (url.includes('/tool-result')) {
        const execId = new URL(url, 'http://localhost').searchParams.get('execution_id') ?? ''
        requestedExecIds.push(execId)
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          execution_id: execId,
          state: 'page',
          source_id: '5'.repeat(64),
          recorded_bytes: 24,
          is_error: false,
          page: {
            ok: true,
            offset: 0,
            next_offset: 24,
            total_bytes: 24,
            eof: true,
            content: `hydrated:${execId}`,
            encoding: 'utf-8',
          },
        })
      }
      return jsonResponse({})
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(container.querySelector('[data-testid="chat-tool-group"]')).not.toBeNull()
    })
    // Default Tools: summary -> zero eager /tool-result fetches
    expect(requestedExecIds).toHaveLength(0)

    // Open 표시 ▾ PopoverMenu and click Tools toggle: summary -> full
    fireEvent.click(container.querySelector('[data-testid="chat-display-menu"]') as HTMLButtonElement)
    const toggleBtn = container.querySelector('[data-testid="chat-toggle-tools"]') as HTMLButtonElement
    fireEvent.click(toggleBtn)
    expect(toggleBtn.textContent).toContain('전체')

    // Wait for latest 8 (exec-full-05 .. exec-full-12) to hydrate
    await waitFor(() => {
      expect(container.textContent).toContain('hydrated:exec-full-12')
      expect(container.textContent).toContain('hydrated:exec-full-05')
    })

    // Wait an extra tick to verify NO cascading fetch storm for older cards 01..04
    await new Promise((r) => setTimeout(r, 30))
    expect(requestedExecIds.sort()).toEqual([
      'exec-full-05',
      'exec-full-06',
      'exec-full-07',
      'exec-full-08',
      'exec-full-09',
      'exec-full-10',
      'exec-full-11',
      'exec-full-12',
    ])

    // Older card #1 still offers explicit "실행 결과 불러오기" button
    const cards = Array.from(container.querySelectorAll('[data-testid="chat-tool-card"]')) as HTMLDetailsElement[]
    expect(cards[0]!.textContent).toContain('실행 결과 불러오기')
    expect(cards[0]!.textContent).not.toContain('hydrated:exec-full-01')
  })

  it('does not flash previous keeper messages or issue cross-keeper /tool-result fetches on keeper switch in Tools: full mode', async () => {
    const toolResultUrls: string[] = []
    let resolveBetaHistory!: (res: Response) => void
    const betaHistoryPending = new Promise<Response>((resolve) => {
      resolveBetaHistory = resolve
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/keepers/keeper-alpha/chat/history/page')) {
        return jsonResponse({
          messages: [
            {
              id: 'alpha-tool-1',
              role: 'tool',
              content: '{"path":"alpha.txt"}',
              ts: 1000,
              tool_call_name: 'Read',
              execution_id: 'exec-alpha-1',
            },
          ],
          has_more: false,
          next_cursor: null,
        })
      }
      if (url.includes('/keepers/keeper-beta/chat/history/page')) {
        return betaHistoryPending
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      if (url.includes('/tool-result')) {
        toolResultUrls.push(url)
        const parsed = new URL(url, 'http://localhost')
        const execId = parsed.searchParams.get('execution_id') ?? ''
        if (parsed.pathname.includes('/keepers/keeper-alpha/') && execId === 'exec-alpha-1') {
          return jsonResponse({
            keeper: 'keeper-alpha',
            execution_id: 'exec-alpha-1',
            state: 'page',
            source_id: 'a'.repeat(64),
            recorded_bytes: 17,
            is_error: false,
            page: {
              ok: true,
              offset: 0,
              next_offset: 17,
              total_bytes: 17,
              eof: true,
              content: 'alpha-tool-output',
              encoding: 'utf-8',
            },
          })
        }
        if (parsed.pathname.includes('/keepers/keeper-beta/') && execId === 'exec-beta-1') {
          return jsonResponse({
            keeper: 'keeper-beta',
            execution_id: 'exec-beta-1',
            state: 'page',
            source_id: 'b'.repeat(64),
            recorded_bytes: 16,
            is_error: false,
            page: {
              ok: true,
              offset: 0,
              next_offset: 16,
              total_bytes: 16,
              eof: true,
              content: 'beta-tool-output',
              encoding: 'utf-8',
            },
          })
        }
        return jsonResponse({ error: 'tool execution not found' }, 404)
      }
      return jsonResponse({})
    }))

    const onInspect = vi.fn()
    const onMutated = vi.fn()
    const view = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper({ name: 'keeper-alpha' })} onInspect=${onInspect} onMutated=${onMutated} />`,
    )

    await waitFor(() => {
      expect(view.container.querySelector('[data-testid="chat-tool-card"]')).not.toBeNull()
    })

    // Switch to Tools: full mode via 표시 ▾ PopoverMenu and confirm keeper-alpha hydrates its persisted tool card
    fireEvent.click(view.container.querySelector('[data-testid="chat-display-menu"]') as HTMLButtonElement)
    const toggleBtn = view.container.querySelector('[data-testid="chat-toggle-tools"]') as HTMLButtonElement
    fireEvent.click(toggleBtn)
    expect(toggleBtn.textContent).toContain('전체')

    await waitFor(() => {
      expect(view.container.textContent).toContain('alpha-tool-output')
    })
    expect(
      toolResultUrls.filter((u) => u.includes('/keepers/keeper-alpha/tool-result') && u.includes('execution_id=exec-alpha-1')),
    ).toHaveLength(1)

    // Rerender with keeper-beta while keeper-beta history is still in flight
    view.rerender(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper({ name: 'keeper-beta' })} onInspect=${onInspect} onMutated=${onMutated} />`,
    )

    // Previous keeper's messages must not flash and ZERO cross-keeper fetches may fire
    expect(view.container.querySelector('[data-testid="chat-tool-card"]')).toBeNull()
    expect(view.container.textContent).not.toContain('alpha-tool-output')
    expect(
      toolResultUrls.filter((u) => u.includes('/keepers/keeper-beta/tool-result') && u.includes('execution_id=exec-alpha-1')),
    ).toHaveLength(0)

    // Resolve keeper-beta history with its own persisted tool card
    resolveBetaHistory(jsonResponse({
      messages: [
        {
          id: 'beta-tool-1',
          role: 'tool',
          content: '{"path":"beta.txt"}',
          ts: 2000,
          tool_call_name: 'Read',
          execution_id: 'exec-beta-1',
        },
      ],
      has_more: false,
      next_cursor: null,
    }))

    await waitFor(() => {
      expect(view.container.textContent).toContain('beta-tool-output')
    })

    expect(view.container.textContent).not.toContain('alpha-tool-output')
    expect(
      toolResultUrls.filter((u) => u.includes('/keepers/keeper-beta/tool-result') && u.includes('execution_id=exec-alpha-1')),
    ).toHaveLength(0)
    expect(
      toolResultUrls.filter((u) => u.includes('/keepers/keeper-beta/tool-result') && u.includes('execution_id=exec-beta-1')),
    ).toHaveLength(1)
  })
})

describe('KeeperToolCallInspector & Work/Debug Companion QuickPeekDrawer Wiring', () => {
  beforeEach(setupAuth)
  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.restoreAllMocks()
  })

  it('wires KeeperToolCallInspector from Work & Sandbox and Debug Companion, shows preview while loading, paginates /tool-result, and toggles raw JSON', async () => {
    const sampleRow: KeeperToolCallEntry = {
      ts: 1_700_000_200,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'Read',
      duration_ms: 42,
      outcome: 'succeeded',
      execution_id: 'exec-inspect-1',
      turn: 7,
      result_bytes: 32_768,
      truncated_to: 4000,
      input: { path: 'lib/keeper/keeper_agent_run.ml', start_line: 1 },
      output: 'truncated preview head...',
    }

    let resolvePage0!: (res: Response) => void
    const page0Pending = new Promise<Response>((resolve) => {
      resolvePage0 = resolve
    })
    const srcInspector = '7'.repeat(64)
    const toolResultUrls: string[] = []

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-calls')) {
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          count: 1,
          health: 'ok',
          entries: [sampleRow],
        })
      }
      const parsed = new URL(url, 'http://localhost')
      const op = parsed.pathname === '/graphql' ? parsed.searchParams.get('operationName') : null
      if (url.includes('/tool-stats')) {
        return jsonResponse({ keeper: 'code-reviewer-sister', window_hours: 24, total_entries: 1, tools: [] })
      }
      if (url.includes('/operator-note')) {
        return jsonResponse({ keeper: 'code-reviewer-sister', pending: false,
          note: { text: 'Already passed on', created_by: 'op', created_at: 1, consumed_at: 2, consumed_turn: 1 } })
      }
      if (isKeeperSandboxGqlUrl(url, 'code-reviewer-sister')) {
        return jsonResponse(keeperSandboxFoundGqlBody({ keeper: 'code-reviewer-sister', backend: 'microvm' }))
      }
      if (op === 'KeeperLinkedTasksApiQuery') {
        return jsonResponse({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [],
            },
          },
        })
      }
      if (url.includes('/turn-records')) {
        return jsonResponse({ keeper: 'code-reviewer-sister', count: 0, live_turn_in_progress: false, health: 'ok', entries: [] })
      }
      if (url.includes('/raw-traces')) {
        return jsonResponse({ turns: [] })
      }
      if (url.includes('/tool-result')) {
        toolResultUrls.push(url)
        const sp = new URL(url, 'http://localhost').searchParams
        const offset = Number(sp.get('offset') ?? '0')
        if (offset === 0) return page0Pending
        expect(sp.get('source_id')).toBe(srcInspector)
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          execution_id: 'exec-inspect-1',
          state: 'page',
          source_id: srcInspector,
          recorded_bytes: 32_768,
          is_error: false,
          page: {
            ok: true,
            offset: 16_384,
            next_offset: 32_768,
            total_bytes: 32_768,
            eof: true,
            content: '"tail":"complete"}',
            encoding: 'utf-8',
          },
        })
      }
      return jsonResponse({})
    }))

    // 1. Verify Work & Sandbox wires render() -> KeeperToolCallInspector
    const workInspected: WorkspaceInspectPayload[] = []
    const ws = render(
      html`<${KeeperWorkSandboxTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${(p: WorkspaceInspectPayload) => workInspected.push(p)} />`,
    )
    await waitFor(() => {
      expect(ws.container.textContent).toContain('Read')
    })
    const rowEl = ws.container.querySelector('tbody tr') as HTMLElement
    expect(rowEl).not.toBeNull()
    fireEvent.click(rowEl)
    expect(workInspected).toHaveLength(1)
    expect(workInspected[0]!.kind).toBe('tool_call')
    expect(workInspected[0]!.render).toBeTypeOf('function')

    // 2. Verify Debug Companion Trace tab ALSO wires render() -> KeeperToolCallInspector
    const dbgInspected: WorkspaceInspectPayload[] = []
    const dbg = render(
      html`<${KeeperDebugCompanion} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onClose=${vi.fn()} onInspect=${(p: WorkspaceInspectPayload) => dbgInspected.push(p)} />`,
    )
    await waitFor(() => {
      expect(dbg.container.textContent).toContain('최근 도구 호출 (1)')
    })
    const dbgBtn = Array.from(dbg.container.querySelectorAll('button.kp-kv-box')).find((b) => b.textContent?.includes('Read'))!
    fireEvent.click(dbgBtn)
    expect(dbgInspected).toHaveLength(1)
    expect(dbgInspected[0]!.render).toBeTypeOf('function')

    cleanup()

    // 3. Render the inspector payload and verify primary meta inline + secondary meta collapsed + preview-while-loading -> page 0 -> page 1 -> raw JSON toggle
    const insp = render(html`${workInspected[0]!.render!()}`)
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-meta"]')?.textContent).toContain('Read')
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-meta"]')?.textContent).toContain('42ms')
    const secondaryMeta = insp.container.querySelector('[data-testid="tool-call-inspector-secondary-meta"]') as HTMLDetailsElement | null
    expect(secondaryMeta).not.toBeNull()
    expect(secondaryMeta?.open).toBe(false)
    expect(secondaryMeta?.textContent).toContain('exec: exec-inspect-1')
    expect(secondaryMeta?.textContent).toContain('Turn #7')
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-input"]')?.textContent).toContain('lib/keeper/keeper_agent_run.ml')
    // Preview shows immediately while page 0 is still loading
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-loading"]')).not.toBeNull()
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-output"]')?.textContent).toContain('truncated preview head...')

    // Resolve page 0 (eof: false)
    resolvePage0(jsonResponse({
      keeper: 'code-reviewer-sister',
      execution_id: 'exec-inspect-1',
      state: 'page',
      source_id: srcInspector,
      recorded_bytes: 32_768,
      is_error: false,
      page: {
        ok: true,
        offset: 0,
        next_offset: 16_384,
        total_bytes: 32_768,
        eof: false,
        content: '{"head":"part0",',
        encoding: 'utf-8',
      },
    }))

    await waitFor(() => {
      expect(insp.container.querySelector('[data-testid="tool-call-inspector-pager"]')).not.toBeNull()
      expect(insp.container.textContent).toContain('16.0 KB / 32.0 KB')
    })

    // Click "더 불러오기 (+16KB)" -> appends page 1 and pretty-prints complete JSON
    const moreBtn = Array.from(insp.container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '더 불러오기 (+16KB)')!
    fireEvent.click(moreBtn)

    await waitFor(() => {
      const out = insp.container.querySelector('[data-testid="tool-call-inspector-output"]')?.textContent ?? ''
      expect(out).toContain('"head": "part0"')
      expect(out).toContain('"tail": "complete"')
      expect(insp.container.querySelector('[data-testid="tool-call-inspector-pager"]')).toBeNull()
    })
    expect(toolResultUrls).toHaveLength(2)

    // Raw JSON toggle
    const rawToggle = insp.container.querySelector('[data-testid="tool-call-raw-toggle"]') as HTMLButtonElement
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-raw"]')).toBeNull()
    fireEvent.click(rawToggle)
    expect(insp.container.querySelector('[data-testid="tool-call-inspector-raw"]')?.textContent).toContain('"execution_id": "exec-inspect-1"')
  })

  it('handles 409 Conflict recovery and clean abort on unmount inside KeeperToolCallInspector', async () => {
    const srcOld = 'a'.repeat(64)
    const srcNew = 'b'.repeat(64)
    let page0Count = 0
    let capturedSignal: AbortSignal | undefined

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      capturedSignal = init?.signal ?? undefined
      const sp = new URL(url, 'http://localhost').searchParams
      const offset = Number(sp.get('offset') ?? '0')
      if (offset > 0) {
        return jsonResponse({ error: 'Original result source changed; retry this execution' }, 409)
      }
      page0Count += 1
      if (page0Count === 1) {
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          execution_id: 'exec-insp-409',
          state: 'page',
          source_id: srcOld,
          recorded_bytes: 20_000,
          is_error: false,
          page: {
            ok: true,
            offset: 0,
            next_offset: 10_000,
            total_bytes: 20_000,
            eof: false,
            content: 'initial-chunk-before-409',
            encoding: 'utf-8',
          },
        })
      }
      return jsonResponse({
        keeper: 'code-reviewer-sister',
        execution_id: 'exec-insp-409',
        state: 'page',
        source_id: srcNew,
        recorded_bytes: 18,
        is_error: false,
        page: {
          ok: true,
          offset: 0,
          next_offset: 18,
          total_bytes: 18,
          eof: true,
          content: page0Count === 2 ? 'reloaded-after-409' : 'reloaded-after-epoch',
          encoding: 'utf-8',
        },
      })
    }))

    const entry: KeeperToolCallEntry = {
      ts: 1_700_000_300,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'Execute',
      duration_ms: 88,
      outcome: 'succeeded',
      execution_id: 'exec-insp-409',
      input: { command: 'echo hi' },
      output: 'preview',
    }

    const view = render(html`<${KeeperToolCallInspector} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} entry=${entry} />`)
    await waitFor(() => {
      expect(view.container.textContent).toContain('initial-chunk-before-409')
    })

    const moreBtn = Array.from(view.container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '더 불러오기 (+16KB)')!
    fireEvent.click(moreBtn)

    await waitFor(() => {
      expect(view.container.querySelector('[data-testid="tool-call-inspector-load-more-error"]')).not.toBeNull()
      expect(view.container.textContent).toContain('처음부터 다시 불러오기')
    })

    const inspectorErr = view.getByTestId('tool-call-inspector-load-more-error')
    expect(inspectorErr.getAttribute('role')).toBeNull()
    const inspectorAlert = inspectorErr.querySelector('[role="alert"]')
    const resetBtn = Array.from(view.container.querySelectorAll('button')).find((b) => b.textContent?.trim() === '처음부터 다시 불러오기')!
    expect(inspectorAlert).not.toBeNull()
    expect(inspectorAlert?.contains(resetBtn)).toBe(false)
    fireEvent.click(resetBtn)

    await waitFor(() => {
      expect(view.container.textContent).toContain('reloaded-after-409')
    })

    sessionEpoch.value = sessionEpoch.peek() + 1
    await waitFor(() => {
      expect(view.container.textContent).toContain('reloaded-after-epoch')
      expect(view.container.textContent).not.toContain('reloaded-after-409')
    })

    // Unmount aborts any new pending fetch cleanly
    vi.stubGlobal('fetch', vi.fn((_input: RequestInfo | URL, init?: RequestInit) => {
      capturedSignal = init?.signal ?? undefined
      return new Promise<Response>(() => {})
    }))
    const view2 = render(html`<${KeeperToolCallInspector} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} entry=${{ ...entry, execution_id: 'exec-abort-test' }} />`)
    await waitFor(() => {
      expect(capturedSignal).toBeDefined()
    })
    view2.unmount()
    expect(capturedSignal?.aborted).toBe(true)
  })

  it('preserves prior UTF-8 content on mixed utf-8 -> base64 continuation and falls back to execCommand copy cleanly', async () => {
    const srcMix = 'c'.repeat(64)
    const s0 = applyToolResultPage(undefined, {
      state: 'page',
      executionId: 'exec-mixed-bin',
      sourceId: srcMix,
      offset: 0,
      nextOffset: 12,
      totalBytes: 64,
      recordedBytes: 64,
      eof: false,
      encoding: 'utf-8',
      content: 'utf8-prefix!',
      isError: false,
    })
    expect(s0.rawContent).toBe('utf8-prefix!')
    expect(s0.displayContent).toBe('utf8-prefix!')
    expect(s0.isBinary).toBe(false)

    const s1 = applyToolResultPage(
      s0,
      {
        state: 'page',
        executionId: 'exec-mixed-bin',
        sourceId: srcMix,
        offset: 12,
        nextOffset: 44,
        totalBytes: 64,
        recordedBytes: 64,
        eof: false,
        encoding: 'base64',
        content: '[binary/base64 · 64B]',
        isError: false,
      },
      { append: true },
    )
    expect(s1.status).toBe('loaded')
    expect(s1.rawContent).toBe('utf8-prefix!')
    expect(s1.displayContent).toBe('utf8-prefix!\n\n[binary/base64 · 64B]')
    expect(s1.eof).toBe(false)
    expect(s1.isBinary).toBe(true)
    expect(formatToolResultProgress(s1)).toBe('44 B / 64 B')

    // Verify throw-safe execCommand('copy') fallback when navigator.clipboard is unavailable
    const origClipboard = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
    const origExecCommand = document.execCommand
    const execMock = vi.fn(() => true)
    Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true })
    document.execCommand = execMock
    try {
      const copied = await copyTextToClipboard('fallback-copy-payload')
      expect(copied).toBe(true)
      expect(execMock).toHaveBeenCalledWith('copy')
      expect(document.querySelector('.kp-sr-copy-buffer')).toBeNull()
    } finally {
      if (origClipboard) {
        Object.defineProperty(navigator, 'clipboard', origClipboard)
      }
      document.execCommand = origExecCommand
    }
  })

  it('aborts prior fetch and hydrates the new execution when entry prop changes in-place, and uses UTF-8 byte length for truncation badge', async () => {
    const signalsByExec = new Map<string, AbortSignal>()
    const koreanPreview = '한글출력확인' // 6 UTF-16 code units, 18 UTF-8 bytes
    const entryA: KeeperToolCallEntry = {
      ts: 1_700_000_400,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'Read',
      duration_ms: 15,
      outcome: 'succeeded',
      execution_id: 'exec-switch-a',
      result_bytes: 18,
      input: { path: 'a.txt' },
      output: koreanPreview,
    }
    const entryB: KeeperToolCallEntry = {
      ts: 1_700_000_401,
      record_kind: 'tool_call',
      keeper: 'code-reviewer-sister',
      tool: 'Grep',
      duration_ms: 21,
      outcome: 'succeeded',
      execution_id: 'exec-switch-b',
      result_bytes: 20,
      input: { pattern: 'foo' },
      output: 'preview-b',
    }

    vi.stubGlobal('fetch', vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const execId = new URL(url, 'http://localhost').searchParams.get('execution_id') ?? ''
      if (init?.signal) signalsByExec.set(execId, init.signal)
      if (execId === 'exec-switch-a') {
        // Keep A pending until entry switches to B
        return new Promise<Response>(() => {})
      }
      return Promise.resolve(jsonResponse({
        keeper: 'code-reviewer-sister',
        execution_id: 'exec-switch-b',
        state: 'page',
        source_id: 'd'.repeat(64),
        recorded_bytes: 20,
        is_error: false,
        page: {
          ok: true,
          offset: 0,
          next_offset: 20,
          total_bytes: 20,
          eof: true,
          content: 'hydrated-entry-b-ok!',
          encoding: 'utf-8',
        },
      }))
    }))

    const view = render(html`<${KeeperToolCallInspector} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} entry=${entryA} />`)
    await waitFor(() => {
      expect(signalsByExec.has('exec-switch-a')).toBe(true)
    })
    // Non-ASCII preview with exact UTF-8 byte match must NOT falsely show "잘림"
    expect(view.container.querySelector('[data-testid="tool-call-inspector-meta"]')?.textContent).not.toContain('잘림')

    // Rerender in-place with entryB while drawer stays mounted
    view.rerender(html`<${KeeperToolCallInspector} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} entry=${entryB} />`)

    await waitFor(() => {
      expect(signalsByExec.get('exec-switch-a')?.aborted).toBe(true)
      expect(view.container.querySelector('[data-testid="tool-call-inspector-output"]')?.textContent).toContain('hydrated-entry-b-ok!')
    })
  })

  it('resets expand & full-height state on sessionEpoch change and supports post-eviction manual reload past MAX_TOOL_RESULT_CACHE', async () => {
    const fetchCounts = new Map<string, number>()
    const longBody = 'L'.repeat(700)
    const messages = Array.from({ length: 51 }, (_, idx) => {
      const n = String(idx + 1).padStart(2, '0')
      return {
        id: `evict-row-${n}`,
        role: 'tool',
        content: JSON.stringify({ n: idx + 1 }),
        ts: 2000 + idx,
        tool_call_name: 'Read',
        execution_id: `exec-evict-${n}`,
      }
    })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      if (url.includes('/tool-result')) {
        const execId = new URL(url, 'http://localhost').searchParams.get('execution_id') ?? ''
        fetchCounts.set(execId, (fetchCounts.get(execId) ?? 0) + 1)
        return jsonResponse({
          keeper: 'code-reviewer-sister',
          execution_id: execId,
          state: 'page',
          source_id: 'e'.repeat(64),
          recorded_bytes: longBody.length,
          is_error: false,
          page: {
            ok: true,
            offset: 0,
            next_offset: longBody.length,
            total_bytes: longBody.length,
            eof: true,
            content: `${execId}:${longBody}`,
            encoding: 'utf-8',
          },
        })
      }
      return jsonResponse({})
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(container.querySelector('[data-testid="chat-tool-group"]')).not.toBeNull()
    })
    const groupDetails = container.querySelector('[data-testid="chat-tool-group"] details') as HTMLDetailsElement
    groupDetails.open = true
    fireEvent(groupDetails, new Event('toggle'))

    const cards = Array.from(container.querySelectorAll('[data-testid="chat-tool-card"]')) as HTMLDetailsElement[]
    expect(cards).toHaveLength(51)

    // Open card #1 and expand its full-height toggle
    cards[0]!.open = true
    fireEvent(cards[0]!, new Event('toggle'))
    await waitFor(() => {
      expect(cards[0]!.textContent).toContain('exec-evict-01:')
    })
    const fullHeightBtn = Array.from(cards[0]!.querySelectorAll('button')).find((b) => b.textContent?.trim() === '전체 높이')!
    fireEvent.click(fullHeightBtn)
    await waitFor(() => {
      expect(cards[0]!.querySelector('.kp-block-pre--expanded')).not.toBeNull()
    })

    // Open cards #2..#51 (50 more entries) to evict exec-evict-01 from MAX_TOOL_RESULT_CACHE (50)
    for (let i = 1; i < 51; i += 1) {
      cards[i]!.open = true
      fireEvent(cards[i]!, new Event('toggle'))
    }
    await waitFor(() => {
      expect(cards[50]!.textContent).toContain('exec-evict-51:')
      expect(cards[0]!.textContent).toContain('실행 결과 불러오기')
    })
    expect(fetchCounts.get('exec-evict-01')).toBe(1)

    // Clicking "실행 결과 불러오기" on evicted card #1 must re-fetch instead of no-oping
    const reloadEvictedBtn = Array.from(cards[0]!.querySelectorAll('button')).find((b) => b.textContent?.trim() === '실행 결과 불러오기')!
    fireEvent.click(reloadEvictedBtn)
    await waitFor(() => {
      expect(fetchCounts.get('exec-evict-01')).toBe(2)
      expect(cards[0]!.textContent).toContain('exec-evict-01:')
    })

    // Triggering a sessionEpoch change must reset expand & full-height state cleanly
    sessionEpoch.value = sessionEpoch.peek() + 1
    await waitFor(() => {
      const groupAfter = container.querySelector('[data-testid="chat-tool-group"] details') as HTMLDetailsElement | null
      expect(groupAfter).not.toBeNull()
      expect(groupAfter!.open).toBe(false)
      const firstCardAfter = container.querySelector('[data-testid="chat-tool-card"]') as HTMLDetailsElement
      expect(firstCardAfter.open).toBe(false)
      expect(container.querySelector('.kp-block-pre--expanded')).toBeNull()
    })
  })

  it('independently folds extreme 38-param Args and 22KB inline Result with byte/line badges and Tree mode pagination', async () => {
    const argsObj: Record<string, string> = {}
    for (let i = 1; i <= 38; i += 1) {
      argsObj[`param_${String(i).padStart(2, '0')}`] = `extreme_arg_${i}`
    }
    const resultObj = {
      status: 'ok',
      records: Array.from({ length: 40 }, (_, i) => ({
        idx: i + 1,
        blob: 'X'.repeat(500),
      })),
    }
    const messages = [
      {
        id: 'extreme-tool-row-1',
        role: 'tool',
        content: '',
        ts: 3001,
        tool_call_name: 'masc_extreme_diagnostic_analyzer_38_params_22kb_json',
        tool_input: argsObj,
        tool_output: resultObj,
      },
    ]

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      return jsonResponse({})
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(container.querySelector('[data-testid="chat-tool-card"]')).not.toBeNull()
    })

    const card = container.querySelector('[data-testid="chat-tool-card"]') as HTMLDetailsElement
    card.open = true
    fireEvent(card, new Event('toggle'))

    await waitFor(() => {
      const bars = container.querySelectorAll('[data-testid="tool-section-bar"]')
      expect(bars).toHaveLength(2)
    })

    const bars = Array.from(container.querySelectorAll<HTMLElement>('[data-testid="tool-section-bar"]'))
    // Both Args (38 params) and inline Result (>20KB) default to folded with byte/line badges
    expect(bars[0]!.getAttribute('data-folded')).toBe('true')
    expect(bars[1]!.getAttribute('data-folded')).toBe('true')
    const metas = Array.from(container.querySelectorAll<HTMLElement>('[data-testid="tool-section-meta"]'))
    expect(metas).toHaveLength(2)
    expect(metas[0]!.textContent).toContain('줄')
    expect(metas[1]!.textContent).toContain('KB')
    expect(container.querySelectorAll('[data-testid="tool-section-preview"]')).toHaveLength(2)

    // Unfold Args independently: Result remains folded
    const argsFoldBtn = bars[0]!.querySelector<HTMLButtonElement>('[data-testid="tool-section-fold-toggle"]')!
    expect(argsFoldBtn.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(argsFoldBtn)

    await waitFor(() => {
      const updatedBars = container.querySelectorAll('[data-testid="tool-section-bar"]')
      expect(updatedBars[0]!.getAttribute('data-folded')).toBe('false')
      expect(updatedBars[1]!.getAttribute('data-folded')).toBe('true')
    })

    // Switch unfolded Args to Tree mode -> 30-key object pagination with remaining 8 keys
    const treeToggleBtn = container.querySelector<HTMLButtonElement>('[data-testid="tool-section-tree-toggle"]')!
    expect(treeToggleBtn).not.toBeNull()
    fireEvent.click(treeToggleBtn)

    await waitFor(() => {
      expect(container.querySelector('[data-testid="tool-section-tree"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="spv-object-more"]')?.textContent).toContain('남은 8개')
    })

    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="spv-object-more"]')!)
    await waitFor(() => {
      expect(container.querySelector('[data-testid="tool-section-tree"]')?.textContent).toContain('"param_38"')
      expect(container.querySelector('[data-testid="spv-object-more"]')).toBeNull()
    })

    // Open Debug Companion -> renders resizable SplitHandle
    const debugBtn = Array.from(container.querySelectorAll<HTMLButtonElement>('button')).find((b) =>
      b.textContent?.includes('디버그'),
    )
    if (debugBtn) {
      fireEvent.click(debugBtn)
      await waitFor(() => {
        expect(container.querySelector('[data-testid="keeper-companion-split-handle"]')).not.toBeNull()
      })
    }
  })
})

describe('Tool card shows a file payload as code', () => {
  beforeEach(setupAuth)
  afterEach(() => {
    cleanup()
    releaseAllViewStreams()
    vi.restoreAllMocks()
  })

  it('shows an Edit input as an edit and a Read result as numbered code, each with a toggle back to the raw text', async () => {
    const messages = [
      {
        id: 'source-tool-row-1',
        role: 'tool',
        content: '',
        ts: 4001,
        tool_call_name: 'Edit',
        tool_input: { file_path: 'lib/a.ml', old_string: 'let x = 1', new_string: 'let x = 2' },
        tool_output: { ok: true, path: 'lib/a.ml', offset: 7, content: 'let x = 2\n' },
      },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return jsonResponse({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('/chat/operations')) {
        return jsonResponse({ operations: [] })
      }
      return jsonResponse({})
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(container.querySelector('[data-testid="chat-tool-card"]')).not.toBeNull()
    })
    const card = container.querySelector('[data-testid="chat-tool-card"]') as HTMLDetailsElement
    card.open = true
    fireEvent(card, new Event('toggle'))

    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="source-payload"]')).toHaveLength(2)
    })
    const editRows = Array.from(container.querySelectorAll<HTMLElement>('[data-testid="source-edit-diff"] .udiff-row'))
    expect(editRows.map((row) => [row.dataset['kind'], row.querySelector('.udiff-code')?.textContent]))
      .toEqual([['del', 'let x = 1'], ['add', 'let x = 2']])
    expect(Array.from(container.querySelectorAll('.rich-code-gutter')).map((cell) => cell.textContent)).toEqual(['7'])

    const toggles = container.querySelectorAll<HTMLButtonElement>('[data-testid="tool-section-source-toggle"]')
    expect(toggles).toHaveLength(2)
    fireEvent.click(toggles[1]!)
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="source-payload"]')).toHaveLength(1)
      expect(container.querySelector('.kp-block-pre')?.textContent).toContain('"content"')
    })
  })
})
