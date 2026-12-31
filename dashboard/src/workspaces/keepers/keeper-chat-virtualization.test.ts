// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { runFinished } from '../../test-support/keeper-run-frames'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const [keeper] = keeperRosterRows([{ name: 'scout', ownership: { kind: 'operator' } }])
if (!keeper) throw new Error('Expected scout in the operator roster')

function makeHistoryMessages(startIndex: number, count: number, overrides?: (index: number) => Record<string, unknown>) {
  return Array.from({ length: count }, (_, offset) => {
    const index = startIndex + offset
    return {
      id: `m-${index}`,
      role: 'assistant',
      content: `Transcript line ${index}`,
      ts: 1_760_000_000 + index,
      ...(overrides?.(index) ?? {}),
    }
  })
}

function attachVirtualizedBox(logEl: HTMLDivElement, viewportHeight = 600) {
  Object.defineProperty(logEl, 'clientHeight', {
    configurable: true,
    get: () => viewportHeight,
  })
  Object.defineProperty(logEl, 'scrollHeight', {
    configurable: true,
    get: () => {
      const inner = logEl.querySelector<HTMLElement>('[data-testid="keeper-chat-virtual-inner"]')
      if (!inner) return 0
      const parsed = Number.parseFloat(inner.style.height)
      return Number.isFinite(parsed) ? parsed : 0
    },
  })
}

describe('KeeperChatTab hot-feed virtualization', () => {
  beforeEach(() => {
    bumpSessionEpoch()
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('windows a 500-message chat to visible rows plus overscan and keeps bottom-sticking auto-scroll working', async () => {
    const initialBatch = makeHistoryMessages(400, 100)
    const earlierBatch = makeHistoryMessages(0, 400)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname, searchParams } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        if (searchParams.get('cursor') === 'cur-earlier') {
          return Response.json({ messages: earlierBatch, has_more: false, next_cursor: null })
        }
        return Response.json({ messages: initialBatch, has_more: true, next_cursor: 'cur-earlier' })
      }
      if (pathname === '/api/v1/keepers/chat/stream') {
        const sse = `data: ${JSON.stringify({ type: 'TEXT_MESSAGE_CONTENT', delta: 'Live reply 500' })}\n\ndata: ${JSON.stringify(runFinished())}\n\n`
        return new Response(sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 600)

    await waitFor(() => {
      expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull()
      expect(logEl.scrollTop).toBeGreaterThan(0)
    })

    // Load 400 earlier rows so shown.items holds 500 messages.
    fireEvent.click(screen.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull())

    // Simulate scrolling to the top: only top window + overscan mount, far below 500.
    logEl.scrollTop = 0
    fireEvent.scroll(logEl)
    await waitFor(() => {
      expect(view.queryByText('Transcript line 0')).not.toBeNull()
      expect(view.container.querySelector('[data-testid="chat-scroll-bottom"]')).not.toBeNull()
    })
    const topRows = logEl.querySelectorAll('[data-chat-item-key]')
    expect(topRows.length).toBeGreaterThan(0)
    expect(topRows.length).toBeLessThan(40)
    expect(view.queryByText('Transcript line 499')).toBeNull()

    // Jump back to bottom, then send a message: auto-scroll sticks to the new tail.
    fireEvent.click(view.container.querySelector<HTMLButtonElement>('[data-testid="chat-scroll-bottom"]')!)
    fireEvent.scroll(logEl)
    await waitFor(() => {
      expect(view.container.querySelector('[data-testid="chat-scroll-bottom"]')).toBeNull()
      expect(view.queryByText('Transcript line 499')).not.toBeNull()
    })
    const beforeSendScrollTop = logEl.scrollTop

    const composer = screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(composer, { target: { value: 'Follow-up at tail' } })
    fireEvent.keyDown(composer, { key: 'Enter' })

    await waitFor(() => {
      expect(view.queryByText('Live reply 500')).not.toBeNull()
      expect(logEl.scrollTop).toBeGreaterThan(beforeSendScrollTop)
    })
    expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(40)
  })

  it('preserves anchor viewport offset across loadEarlier() prepend without jumping', async () => {
    const initialBatch = makeHistoryMessages(400, 80)
    const earlierBatch = makeHistoryMessages(0, 400)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname, searchParams } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        if (searchParams.get('cursor') === 'cur-earlier') {
          return Response.json({ messages: earlierBatch, has_more: false, next_cursor: null })
        }
        return Response.json({ messages: initialBatch, has_more: true, next_cursor: 'cur-earlier' })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 600)

    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())

    // Scroll up near message m-410 (index 10) with an explicit non-zero offsetTop.
    logEl.scrollTop = 760
    fireEvent.scroll(logEl)
    await waitFor(() => expect(logEl.querySelector('[data-chat-item-key="message:m-410"]')).not.toBeNull())

    const anchorRowBefore = logEl.querySelector<HTMLElement>('[data-chat-item-key="message:m-410"]')!
    const beforeStart = Number.parseFloat(anchorRowBefore.style.transform.replace('translateY(', ''))
    // Position viewport so m-410 sits 24px below viewport top.
    const desiredOffsetTop = 24
    logEl.scrollTop = beforeStart - desiredOffsetTop
    fireEvent.scroll(logEl)

    // Prepend 400 earlier messages -> m-410 moves from index 10 to index 410.
    fireEvent.click(screen.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull())

    const anchorRowAfter = logEl.querySelector<HTMLElement>('[data-chat-item-key="message:m-410"]')
    expect(anchorRowAfter).not.toBeNull()
    expect(anchorRowAfter?.getAttribute('data-index')).toBe('410')
    const afterStart = Number.parseFloat(anchorRowAfter!.style.transform.replace('translateY(', ''))
    expect(afterStart).toBeGreaterThan(beforeStart + 20_000)
    // Viewport scrollTop must shift to keep m-410 at the exact same offsetTop!
    expect(logEl.scrollTop).toBe(afterStart - desiredOffsetTop)
  })

  it('pins off-screen landmark and focused messages in rangeExtractor so useChatLandmark.go() jumps and focuses cleanly', async () => {
    const initialBatch = makeHistoryMessages(400, 100)
    const earlierBatch = makeHistoryMessages(0, 400, (index) =>
      index === 5 ? { role: 'user', speaker_authority: 'owner', content: 'Owner landmark prompt #5' } : {},
    )

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname, searchParams } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        if (searchParams.get('cursor') === 'cur-earlier') {
          return Response.json({ messages: earlierBatch, has_more: false, next_cursor: null })
        }
        return Response.json({ messages: initialBatch, has_more: true, next_cursor: 'cur-earlier' })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    // Picture 'glass' maps to the 'ownerInput' chat landmark -> message #5.
    const view = render(
      html`<${KeeperChatTab}
        keeper=${keeper}
        picture=${{ requested: 'glass', onSelect: vi.fn() }}
        onInspect=${vi.fn()}
        onMutated=${vi.fn()}
      />`,
    )
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 600)

    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())

    // Load the 400 older messages containing the owner landmark at index 5.
    fireEvent.click(screen.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull())

    // Scroll all the way to the bottom (index 499), far away from index 5.
    logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
    fireEvent.scroll(logEl)
    await waitFor(() => expect(view.queryByText('Transcript line 499')).not.toBeNull())
    expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(40)

    // Even while scrolled to index 499, the off-screen landmark at index 5 stays connected via rangeExtractor!
    const landmarkArticle = logEl.querySelector<HTMLElement>('[data-chat-landmark="true"]')
    expect(landmarkArticle).not.toBeNull()
    expect(landmarkArticle?.isConnected).toBe(true)
    expect(landmarkArticle?.textContent).toContain('Owner landmark prompt #5')

    const jumpBtn = view.container.querySelector<HTMLButtonElement>('.kp-chat-jump')
    expect(jumpBtn).not.toBeNull()

    const scrollIntoViewSpy = vi.fn()
    landmarkArticle!.scrollIntoView = scrollIntoViewSpy

    fireEvent.click(jumpBtn!)
    expect(document.activeElement).toBe(landmarkArticle)
    expect(scrollIntoViewSpy).toHaveBeenCalled()
    expect(logEl.scrollTop).toBeLessThan(2000)

    // Notify virtualizer of the jumped scrollTop so surrounding rows (e.g. m-12) mount.
    fireEvent.scroll(logEl)
    await waitFor(() => expect(logEl.querySelector('[data-chat-item-key="message:m-12"] article')).not.toBeNull())

    // Focus a non-landmark message (m-12) and scroll all the way to the bottom:
    // focusedIndex independently keeps m-12 connected via rangeExtractor.
    const nonLandmarkRow = logEl.querySelector<HTMLElement>('[data-chat-item-key="message:m-12"] article')
    expect(nonLandmarkRow).not.toBeNull()
    fireEvent.focus(nonLandmarkRow!)
    logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
    fireEvent.scroll(logEl)
    await waitFor(() => expect(view.queryByText('Transcript line 499')).not.toBeNull())
    expect(logEl.querySelector('[data-chat-item-key="message:m-12"]')).not.toBeNull()
    expect(logEl.querySelector('[data-chat-item-key="message:m-5"]')).not.toBeNull()
    expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(40)
  })

  it('keeps anchor glued during post-prepend ResizeObserver growth and releases settle on user wheel', async () => {
    const callbacks: (() => void)[] = []
    vi.stubGlobal('ResizeObserver', class {
      constructor(cb: () => void) {
        callbacks.push(cb)
      }
      observe() {}
      unobserve() {}
      disconnect() {}
    })

    const initialBatch = makeHistoryMessages(400, 80)
    const earlierBatch = makeHistoryMessages(0, 400)
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname, searchParams } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        if (searchParams.get('cursor') === 'cur-earlier') {
          return Response.json({ messages: earlierBatch, has_more: false, next_cursor: null })
        }
        return Response.json({ messages: initialBatch, has_more: true, next_cursor: 'cur-earlier' })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 600)

    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())

    let simulatedAnchorDrift = 0
    vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
      if (this === logEl) return { top: 0, bottom: 600, height: 600 } as DOMRect
      if (this instanceof HTMLElement && this.dataset.chatItemKey === 'message:m-410') {
        return { top: 24 + simulatedAnchorDrift, bottom: 124 + simulatedAnchorDrift, height: 100 } as DOMRect
      }
      return { top: 0, bottom: 0, height: 0 } as DOMRect
    })

    logEl.scrollTop = 760
    fireEvent.scroll(logEl)
    await waitFor(() => expect(logEl.querySelector('[data-chat-item-key="message:m-410"]')).not.toBeNull())

    fireEvent.click(screen.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull())

    const restoredTop = logEl.scrollTop
    // Simulate newly prepended rows above m-410 measuring 140px taller after commit.
    simulatedAnchorDrift = 140
    act(() => { for (const cb of callbacks) cb() })
    expect(logEl.scrollTop).toBe(restoredTop + 140)

    // User wheel input immediately cancels post-prepend settle so user scrolling is never fought.
    fireEvent.wheel(logEl)
    const afterWheelTop = logEl.scrollTop
    simulatedAnchorDrift = 200
    act(() => { for (const cb of callbacks) cb() })
    expect(logEl.scrollTop).toBe(afterWheelTop)
  })

  it('stays at the bottom in following mode when remounting with already-cached messages on a 600px viewport', async () => {
    const cachedBatch = makeHistoryMessages(0, 100)
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages: cachedBatch, has_more: false, next_cursor: null })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    // Mimic real-browser scrollTo mutating scrollTop (and viewport height present from Render 1).
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('kp-chat-list') ? 600 : 0
    })
    vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (!this.classList.contains('kp-chat-list')) return 0
      const inner = this.querySelector<HTMLElement>('[data-testid="keeper-chat-virtual-inner"]')
      if (inner) {
        const parsed = Number.parseFloat(inner.style.height)
        return Number.isFinite(parsed) ? parsed : 0
      }
      return this.querySelectorAll('article.kp-msg').length * 100
    })
    const originalScrollTo = Object.getOwnPropertyDescriptor(Element.prototype, 'scrollTo')
    Element.prototype.scrollTo = function (
      this: Element,
      optionsOrX?: ScrollToOptions | number,
      y?: number,
    ) {
      const top = typeof optionsOrX === 'number' ? (y ?? 0) : (optionsOrX?.top ?? 0)
      this.scrollTop = top
    }

    try {
      // First mount populates the in-memory message cache for `scout`.
      const first = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      await waitFor(() => expect(first.queryByText('Transcript line 99')).not.toBeNull())
      first.unmount()

      // Remount with 100 already-cached messages: virtualizer attach must NOT reset scrollTop to 0!
      const second = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const logEl = second.getByLabelText('Keeper 대화 기록') as HTMLDivElement
      await waitFor(() => expect(second.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())

      // Simulate browser delivering the post-attach scroll event at current scrollTop.
      fireEvent.scroll(logEl)
      await waitFor(() => expect(second.queryByText('Transcript line 99')).not.toBeNull())
      expect(logEl.scrollTop).toBeGreaterThan(0)
      expect(second.container.querySelector('[data-testid="chat-scroll-bottom"]')).toBeNull()
      expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(40)
    } finally {
      if (originalScrollTo) Object.defineProperty(Element.prototype, 'scrollTo', originalScrollTo)
      else Reflect.deleteProperty(Element.prototype, 'scrollTo')
    }
  })

  it('stays virtualized when an ancestor hides the chat (clientHeight drops 600 -> 0)', async () => {
    const callbacks: (() => void)[] = []
    vi.stubGlobal('ResizeObserver', class {
      constructor(cb: () => void) {
        callbacks.push(cb)
      }
      observe() {}
      unobserve() {}
      disconnect() {}
    })

    const initialBatch = makeHistoryMessages(400, 100)
    const earlierBatch = makeHistoryMessages(0, 400)
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname, searchParams } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        if (searchParams.get('cursor') === 'cur-earlier') {
          return Response.json({ messages: earlierBatch, has_more: false, next_cursor: null })
        }
        return Response.json({ messages: initialBatch, has_more: true, next_cursor: 'cur-earlier' })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    let currentHeight = 600
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('kp-chat-list') ? currentHeight : 0
    })

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())
    fireEvent.click(screen.getByRole('button', { name: '이전 대화 불러오기' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: '이전 대화 불러오기' })).toBeNull())

    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(40)

    // Hide container (display: none -> clientHeight = 0) and trigger ResizeObserver.
    currentHeight = 0
    act(() => { for (const cb of callbacks) cb() })

    expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull()
    expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(40)
  })

  it('falls back to unwindowed rendering when scroll container has zero clientHeight (JSDOM fallback)', async () => {
    const messages = makeHistoryMessages(0, 50)
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const { pathname } = new URL(String(input), window.location.origin)
      if (pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.container.querySelectorAll('article.kp-msg')).toHaveLength(50)
    })
    expect(view.queryByTestId('keeper-chat-virtual-inner')).toBeNull()
  })
})
