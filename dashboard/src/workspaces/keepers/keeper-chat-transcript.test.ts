// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import { runFinished } from '../../test-support/keeper-run-frames'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { observerConnected, startObserverStream } from '../../core/observer'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperMemoryTab } from './keeper-memory-tab'
import {
  absentCompaction,
  finishObserver,
  makeRosterKeeper,
  queuedOperations,
  setUpKeeperScreens,
} from './keeper-screens.test-fixture'

describe('the transcript of a Keeper chat', () => {
  setUpKeeperScreens()

  it('invalidates in-flight earlier-page prepend and resets pagination when reconnect observes an authoritative empty history', async () => {
    const keeper = makeRosterKeeper()
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let cleared = false
    const heldEarlierReads: { signal?: AbortSignal | null; release: () => void }[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const stream = (onStart: (controller: ReadableStreamDefaultController<Uint8Array>) => void, headers = { 'Content-Type': 'text/event-stream' }) =>
      new Response(new ReadableStream<Uint8Array>({ start: onStart }), {
        status: 200,
        headers,
      })

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return stream((c) => { observer = c }, observerHeaders)
      if (url.includes('/chat/history/page')) {
        if (url.includes('cursor=cur-1')) {
          return json({
            messages: [{ id: 'old-1', role: 'assistant', content: 'Loaded earlier page 1', ts: 2 }],
            has_more: true,
            next_cursor: 'cur-2',
          })
        }
        if (url.includes('cursor=cur-2')) {
          const response = json({
            messages: [{ id: 'old-0', role: 'assistant', content: 'Stale delayed earlier row', ts: 1 }],
            has_more: true,
            next_cursor: 'cur-3',
          })
          return new Promise<Response>((resolve) => {
            heldEarlierReads.push({ signal: init?.signal, release: () => resolve(response) })
          })
        }
        if (cleared) {
          return json({ messages: [], has_more: false, next_cursor: null })
        }
        return json({
          messages: [{ id: 'head-1', role: 'assistant', content: 'Latest before clear', ts: 3 }],
          has_more: true,
          next_cursor: 'cur-1',
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      return json({ rows: [] })
    }))

    const initialObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Latest before clear')).toBeTruthy())

    // 1. Load one earlier page so hasLoadedEarlierRef becomes true and nextCursor advances to cur-2
    fireEvent.click(view.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(view.queryByText('Loaded earlier page 1')).toBeTruthy())

    // 2. Start loading cur-2 and hold it in flight across disconnect + authoritative empty reconnect
    fireEvent.click(view.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(heldEarlierReads).toHaveLength(1))

    cleared = true
    await finishObserver(observer, initialObserver)
    await waitFor(() => expect(observerConnected.value).toBe(false))

    const recoveredObserver = startObserverStream({ autoReconnect: false })
    await waitFor(() => {
      expect(view.queryByText('Latest before clear')).toBeNull()
      expect(view.queryByText('Loaded earlier page 1')).toBeNull()
      expect(view.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull()
    })
    expect(heldEarlierReads[0]?.signal?.aborted).toBe(true)

    // 3. Even if the delayed earlier-page response settles after abort, stale rows and old cursor stay dropped
    await act(async () => heldEarlierReads[0]?.release())
    await new Promise((r) => setTimeout(r, 30))
    expect(view.queryByText('Stale delayed earlier row')).toBeNull()
    expect(view.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull()

    view.unmount()
    await finishObserver(observer, recoveredObserver)
  })

  it('shows autonomous turns from the transcript route among direct rows only while 메모리·내부 is shown', async () => {
    const keeper = makeRosterKeeper()
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const transcriptReads: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) {
        return json({
          messages: [
            { id: 'd-1', role: 'user', content: 'Direct question', ts: 10 },
            { id: 'd-2', role: 'assistant', content: 'Direct answer', ts: 30 },
          ],
          has_more: false,
          next_cursor: null,
        })
      }
      if (url.endsWith('/chat/history')) {
        transcriptReads.push(url)
        // The transcript route repeats the chat-store tail before its autonomous rows.
        // More retained turns than the render window must not push direct rows out.
        return json([
          { id: 'd-2', role: 'assistant', content: 'Direct answer', ts: 30 },
          { id: 'autonomous:t-1', role: 'assistant', ts: 20, content: 'Approved the radio script',
            autonomous_turn: { turn_id: 't-1' } },
          ...Array.from({ length: 130 }, (_, i) => ({
            id: `autonomous:later-${i}`, role: 'assistant', ts: 40 + i, content: `Later turn ${i}`,
            autonomous_turn: { turn_id: `later-${i}` },
          })),
        ])
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      return json({ rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('Direct answer')).toBeTruthy())
    expect(view.queryByTestId('chat-autonomous-card')).toBeNull()
    expect(transcriptReads).toHaveLength(0)

    fireEvent.click(view.getByTestId('chat-display-menu'))
    fireEvent.click(view.getByTestId('chat-toggle-internal'))
    await waitFor(() => expect(view.getAllByTestId('chat-autonomous-card')).toHaveLength(131))
    expect(view.getAllByTestId('chat-autonomous-card')[0]!.textContent).toContain('Approved the radio script')
    const rows = [...view.container.querySelectorAll('.kp-msg')].map((row) => row.textContent ?? '')
    const at = (text: string) => rows.findIndex((row) => row.includes(text))
    expect(at('Direct question')).toBeGreaterThanOrEqual(0)
    expect(at('Direct question')).toBeLessThan(at('Approved the radio script'))
    expect(at('Approved the radio script')).toBeLessThan(at('Direct answer'))
    expect(view.getAllByText('Direct answer')).toHaveLength(1)
    expect(at('Direct answer')).toBeLessThan(at('Later turn 0'))

    // Hiding again drops the turns. The saved choice goes back to the default.
    fireEvent.click(view.getByTestId('chat-toggle-internal'))
    await waitFor(() => expect(view.queryByTestId('chat-autonomous-card')).toBeNull())
  })

  it('auto-scrolls Chat on load/send, shows jump-to-bottom pill when scrolled up, preserves anchor on prepend, updates user badge to Delivered, and guards /btw IME Enter', async () => {
    const streamCalls: Record<string, unknown>[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) {
        if (url.includes('cursor=cur-older')) {
          return json({
            messages: [
              { id: 'old-1', role: 'user', content: 'Earlier question', ts: 1_700_000_001 },
              { id: 'old-2', role: 'assistant', content: 'Earlier answer', ts: 1_700_000_002 },
            ],
            has_more: false,
            next_cursor: null,
          })
        }
        return json({
          messages: [
            { id: 'm-1', role: 'user', content: 'First msg', ts: 1_700_000_010 },
            { id: 'm-2', role: 'assistant', content: 'Latest msg', ts: 1_700_000_020 },
          ],
          has_more: true,
          next_cursor: 'cur-older',
        })
      }
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.includes('/api/v1/keepers/chat/stream')) {
        const parsed = JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>
        streamCalls.push(parsed)
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Fresh reply' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return json({ entries: [], turns: [] })
    })
    vi.stubGlobal('fetch', mockFetch)

    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    const logEl = chat.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    Object.defineProperty(logEl, 'scrollHeight', {
      configurable: true,
      get: () => logEl.querySelectorAll('article.kp-msg').length * 400,
    })
    Object.defineProperty(logEl, 'clientHeight', { configurable: true, get: () => 400 })
    vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
      if (this === logEl) return { top: 0, bottom: 400, height: 400 } as DOMRect
      if (this instanceof HTMLElement && this.dataset.chatItemKey) {
        const index = Number(this.dataset.index ?? '0')
        const top = index * 400 - logEl.scrollTop
        return { top, bottom: top + 400, height: 400 } as DOMRect
      }
      return { top: 0, bottom: 0, height: 0 } as DOMRect
    })

    // 1. Initial history load (2 msgs -> 800px) scrolls to bottom
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Latest msg')
      expect(logEl.scrollTop).toBe(800)
    })

    // 2. User scrolls up -> jump-to-bottom button appears
    logEl.scrollTop = 100
    fireEvent.scroll(logEl)
    await waitFor(() => {
      expect(chat.container.querySelector('[data-testid="chat-scroll-bottom"]')).not.toBeNull()
    })

    // 3. Loading earlier messages (2 -> 4 msgs, +800px growth) preserves viewport anchor (100 -> 900)
    fireEvent.click(chat.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Earlier question')
      expect(logEl.scrollTop).toBe(900)
    })

    // 4. Sending a new message (4 -> 6 msgs -> 2400px) forces scroll to bottom & transitions user bubble to Delivered
    const composer = chat.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: 'New question' } })
    fireEvent.keyDown(composer, { key: 'Enter' })
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Fresh reply')
      expect(logEl.scrollTop).toBe(2400)
    })
    const userBubbles = chat.container.querySelectorAll('article.kp-msg[data-role="user"]')
    const sentBubble = userBubbles[userBubbles.length - 1]
    expect(sentBubble?.getAttribute('data-delivery-state')).toBe('Delivered')
    expect(sentBubble?.textContent).not.toContain('Delivered')
    expect(sentBubble?.textContent).not.toContain('전송 중')

    // 5. /btw input ignores Korean IME composing Enter and submits on committed Enter
    fireEvent.click(chat.getByRole('button', { name: '/btw 사이드 질의' }))
    const btwInput = chat.getByPlaceholderText('옆 창에서 물어볼 내용을 입력하세요…') as HTMLInputElement
    fireEvent.input(btwInput, { target: { value: '한글 질문' } })
    fireEvent.keyDown(btwInput, { key: 'Enter', isComposing: true })
    expect(streamCalls).toHaveLength(1)

    fireEvent.keyDown(btwInput, { key: 'Enter', isComposing: false })
    await waitFor(() => expect(streamCalls).toHaveLength(2))
    expect(streamCalls[1]!.reply_mode).toBe('side_question')
    expect(streamCalls[1]).not.toHaveProperty('turn_instructions')
  })

  it('keeps Memory recovery tools collapsed and Chat display actions accessible', () => {
    // Memory recovery & retraction tools default collapsed
    vi.stubGlobal('fetch', vi.fn(async () =>
      new Response(JSON.stringify({
        keeper: 'code-reviewer-sister',
        ordinary: { present: false },
        source_bound: { present: false },
        returned: 0,
        undecodable_lines: 0,
        entries: [],
        activity: { events: [], notes: [] },
        compaction: absentCompaction,
        canonical_turns: { present: false },
        memory_digest: { present: false },
        librarian_molt: {},
      }), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    const memView = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} />`)
    fireEvent.click(memView.getByRole('button', { name: '자세히 보기' }))
    const memDisclosure = memView.container.querySelector('[data-testid="memory-tools-disclosure"]') as HTMLDetailsElement | null
    expect(memDisclosure).not.toBeNull()
    expect(memDisclosure?.open).toBe(false)
    memView.unmount()

    // Chat display popover cycling toggles render as honest role="menuitem" actions (not menuitemradio)
    const chatView = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    fireEvent.click(chatView.getByTestId('chat-display-menu'))
    for (const testId of ['chat-toggle-thinking', 'chat-toggle-tools', 'chat-toggle-internal']) {
      const item = chatView.getByTestId(testId)
      expect(item.getAttribute('role')).toBe('menuitem')
      expect(item.getAttribute('aria-checked')).toBeNull()
    }
    chatView.unmount()
  })
})
