// @vitest-environment jsdom

import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { runFinished } from '../../test-support/keeper-run-frames'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'

const [keeper, otherKeeper] = keeperRosterRows([
  { name: 'scout', ownership: { kind: 'operator' } },
  { name: 'nova', ownership: { kind: 'operator' } },
])
if (!keeper || !otherKeeper) throw new Error('Expected scout and nova in the operator roster')

const PNG_BYTES = Uint8Array.from(
  atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII='),
  (c) => c.charCodeAt(0),
)
const SOUND_FONT_BYTES = new Uint8Array(
  readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/soundfont/sonivox.sf2')),
)
const MINIMAL_MIDI_BYTES = new Uint8Array([
  0x4d, 0x54, 0x68, 0x64, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, 0x01, 0x01, 0xe0,
  0x4d, 0x54, 0x72, 0x6b, 0x00, 0x00, 0x00, 0x13,
  0x00, 0xff, 0x51, 0x03, 0x07, 0xa1, 0x20,
  0x00, 0x90, 0x3c, 0x64,
  0x83, 0x60, 0x80, 0x3c, 0x00,
  0x00, 0xff, 0x2f, 0x00,
])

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
    clearWorkspaceMediaCache()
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

    // Notify virtualizer of the restored scrollTop (JSDOM does not emit scroll events on programmatic scrollTop writes).
    fireEvent.scroll(logEl)
    const anchorRowAfter = await waitFor(() => {
      const row = logEl.querySelector<HTMLElement>('[data-chat-item-key="message:m-410"]')
      expect(row).not.toBeNull()
      return row!
    })
    expect(anchorRowAfter.getAttribute('data-index')).toBe('410')
    const afterStart = Number.parseFloat(anchorRowAfter.style.transform.replace('translateY(', ''))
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

  it('pins offscreen rows with active HTML audio playback or open attachment lightbox even after focus moves to composer', async () => {
    const shaAudio = 'a'.repeat(64)
    const shaImg = 'b'.repeat(64)
    const audioUrl = `/api/v1/attachments/att_${shaAudio}`
    const imgUrl = `/api/v1/attachments/att_${shaImg}`
    const messages = makeHistoryMessages(0, 60, (index) => index === 0
      ? {
          content: 'Row 0 with audio and image',
          attachments: [
            {
              id: `att_${shaAudio}`, attachment_id: `att_${shaAudio}`, sha256: shaAudio, url: audioUrl,
              mime_type: 'audio/mpeg', kind: 'audio', bytes: 1024, filename: 'clip.mp3',
            },
            {
              id: `att_${shaImg}`, attachment_id: `att_${shaImg}`, sha256: shaImg, url: imgUrl,
              mime_type: 'image/png', kind: 'image', bytes: PNG_BYTES.byteLength, filename: 'shot.png',
              width: 1, height: 1,
            },
          ],
        }
      : {})

    const originalCreateObjectURL = URL.createObjectURL
    const originalRevokeObjectURL = URL.revokeObjectURL
    URL.createObjectURL = vi.fn(() => 'blob:mock-media')
    URL.revokeObjectURL = vi.fn()

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      if (url.pathname === audioUrl) {
        return new Response(new Uint8Array([1, 2, 3, 4]), {
          status: 200,
          headers: { 'Content-Type': 'audio/mpeg' },
        })
      }
      if (url.pathname === imgUrl) {
        return new Response(PNG_BYTES, {
          status: 200,
          headers: { 'Content-Type': 'image/png' },
        })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    try {
      const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
      attachVirtualizedBox(logEl, 400)

      await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())

      // Scroll to top so row 0 mounts and loads its audio + image attachments.
      logEl.scrollTop = 0
      fireEvent.scroll(logEl)
      const audioEl = await waitFor(() => {
        const el = logEl.querySelector<HTMLAudioElement>('[data-chat-item-key="message:m-0"] audio')
        expect(el).not.toBeNull()
        return el!
      })

      // Start playback, move focus to composer so focusedIndex does NOT pin row 0, and scroll >40 rows away.
      fireEvent(audioEl, new Event('play'))
      const composer = screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
      composer.focus()
      expect(document.activeElement).toBe(composer)

      logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
      fireEvent.scroll(logEl)
      await waitFor(() => expect(view.queryByText('Transcript line 59')).not.toBeNull())

      // Row 0 and its exact <audio> node remain mounted while playing; other rows remain windowed.
      expect(logEl.querySelector('[data-chat-item-key="message:m-0"] audio')).toBe(audioEl)
      expect(logEl.querySelectorAll('[data-chat-item-key]').length).toBeLessThan(35)

      // Once paused, row 0 unmounts while scrolled far away.
      fireEvent(audioEl, new Event('pause'))
      await waitFor(() => expect(logEl.querySelector('[data-chat-item-key="message:m-0"]')).toBeNull())

      // Scroll back to row 0, open the image attachment lightbox, then scroll >40 rows away.
      logEl.scrollTop = 0
      fireEvent.scroll(logEl)
      const openLightboxBtn = await waitFor(() => {
        const btn = logEl.querySelector<HTMLButtonElement>('[data-chat-item-key="message:m-0"] button[aria-haspopup="dialog"]')
        expect(btn).not.toBeNull()
        return btn!
      })
      fireEvent.click(openLightboxBtn)
      await waitFor(() => expect(document.querySelector('[role="dialog"][aria-modal="true"]')).not.toBeNull())

      logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
      fireEvent.scroll(logEl)
      await waitFor(() => expect(view.queryByText('Transcript line 59')).not.toBeNull())

      // Row 0 AND its open lightbox modal survive offscreen scrolling.
      expect(logEl.querySelector('[data-chat-item-key="message:m-0"]')).not.toBeNull()
      expect(document.querySelector('[role="dialog"][aria-modal="true"]')).not.toBeNull()

      // Closing the lightbox releases the pin and lets row 0 unmount offscreen.
      const closeBtn = document.querySelector<HTMLButtonElement>('[role="dialog"][aria-modal="true"] button[aria-label="닫기"]')!
      fireEvent.click(closeBtn)
      await waitFor(() => {
        expect(document.querySelector('[role="dialog"][aria-modal="true"]')).toBeNull()
        expect(logEl.querySelector('[data-chat-item-key="message:m-0"]')).toBeNull()
      })
    } finally {
      URL.createObjectURL = originalCreateObjectURL
      URL.revokeObjectURL = originalRevokeObjectURL
    }
  })

  it('pins an offscreen chat row while its Web Audio MIDI player is playing and releases on stop', async () => {
    const shaMidi = 'c'.repeat(64)
    const midiUrl = `/api/v1/attachments/att_${shaMidi}`
    const messages = makeHistoryMessages(0, 60, (index) => index === 0
      ? {
          content: 'Row 0 with MIDI score',
          attachments: [{
            id: `att_${shaMidi}`, attachment_id: `att_${shaMidi}`, sha256: shaMidi, url: midiUrl,
            mime_type: 'audio/midi', kind: 'audio', bytes: MINIMAL_MIDI_BYTES.byteLength, filename: 'melody.mid',
          }],
        }
      : {})

    class FakeAudioContext {
      readonly sampleRate = 44_100
      readonly destination = {}
      currentTime = 0
      async resume() {}
      async close() {}
      createBuffer(channels: number, frames: number) {
        const data = Array.from({ length: channels }, () => new Float32Array(frames))
        return { getChannelData: (channel: number) => data[channel]! }
      }
      createBufferSource() {
        return { buffer: null, onended: null, connect() {}, disconnect() {}, start() {}, stop() {} }
      }
    }
    vi.stubGlobal('AudioContext', FakeAudioContext)
    vi.spyOn(window, 'setInterval').mockImplementation((() => 1) as unknown as typeof window.setInterval)
    vi.spyOn(window, 'clearInterval').mockImplementation(() => {})

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const parsed = new URL(url, window.location.origin)
      if (parsed.pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      if (parsed.pathname === midiUrl) {
        return new Response(MINIMAL_MIDI_BYTES, { status: 200, headers: { 'Content-Type': 'audio/midi' } })
      }
      if (url.includes('sonivox.sf2')) {
        return new Response(SOUND_FONT_BYTES, { status: 200, headers: { 'Content-Type': 'application/octet-stream' } })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 400)

    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())
    logEl.scrollTop = 0
    fireEvent.scroll(logEl)

    const playBtn = await waitFor(() => {
      const btn = logEl.querySelector<HTMLButtonElement>('[data-chat-item-key="message:m-0"] button[aria-label="악보 재생"]')
      expect(btn).not.toBeNull()
      return btn!
    })

    fireEvent.click(playBtn)
    await waitFor(() => expect(playBtn.getAttribute('aria-label')).toBe('일시정지'))

    // Move focus to composer and scroll >40 rows away: MIDI playback keeps row 0 pinned.
    const composer = screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    composer.focus()
    logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
    fireEvent.scroll(logEl)
    await waitFor(() => expect(view.queryByText('Transcript line 59')).not.toBeNull())
    expect(logEl.querySelector('[data-chat-item-key="message:m-0"] [data-testid="midi-player"]')).not.toBeNull()

    // Stopping MIDI playback releases the pin so row 0 unmounts offscreen.
    const stopBtn = logEl.querySelector<HTMLButtonElement>('[data-chat-item-key="message:m-0"] button[aria-label="정지"]')!
    fireEvent.click(stopBtn)
    await waitFor(() => expect(logEl.querySelector('[data-chat-item-key="message:m-0"]')).toBeNull())
  })

  it('preserves memory recall, autonomous turn <details>, and delegation expansion across offscreen unmount + return, and clears on Keeper switch', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const turnRef = 'direct#41'
    const laterTurnRef = 'direct#511'
    const operation = 'd'.repeat(64)
    const span = (ref: string) => ({ turnRef: ref, openedAt: 10, closedAt: 20 })
    const branch = {
      peer: 'beta', operationRef: operation, relation: 'DISPATCHED', state: 'SUCCEEDED',
      createdAt: 4, startedAt: 5, settledAt: 17, execution: span('beta#6'), returns: [span('direct#508')],
    }

    const messages = [
      {
        id: 'm-0', role: 'assistant', ts: 1_760_000_000,
        content: 'Row 0 with memory and autonomous trace',
        memory_recall: ['Recalled memo alpha'],
        autonomous_turn: { turn_id: 'auto-0', kind: 'heartbeat' },
      },
      {
        id: 'm-1-call', role: 'tool', ts: 1_760_000_001, turn_ref: turnRef,
        tool_call_name: 'masc_keeper_delegate', content: '{}',
        delivery_key: { kind: 'operation', operation_id: 'op-1' },
        transcript_slot: { kind: 'tool_delivery', ordinal: 1 },
      },
      {
        id: 'm-1', role: 'assistant', ts: 1_760_000_002, turn_ref: turnRef,
        content: 'Row 1 with delegation',
        delivery_key: { kind: 'operation_native', operation_id: 'op-1', continuation_id: 'run-1' },
        transcript_slot: { kind: 'terminal_result' },
      },
      ...makeHistoryMessages(2, 58),
    ]

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname.endsWith('/chat/history/page')) {
        if (url.pathname.includes('/keepers/nova/')) {
          return Response.json({ messages: [], has_more: false, next_cursor: null })
        }
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      if (url.pathname.endsWith('/chat/history')) {
        return Response.json([])
      }
      if (url.pathname.endsWith('/graphql') && init?.method === 'POST') {
        const body = JSON.parse(String(init.body)) as { operationName?: string; variables?: Record<string, unknown> }
        if (body.operationName === 'KeeperChatDelegationReplyQuery') {
          return Response.json({ data: { keeperTurnCollaboration: { reply: { status: 'AVAILABLE', text: 'Peer reply survived scroll' } } } })
        }
        if (body.operationName === 'KeeperTurnCollaborationQuery') {
          if (body.variables?.turn === laterTurnRef) {
            return Response.json({ data: { keeperTurnCollaboration: { branches: [branch], partial: false } } })
          }
          return Response.json({
            data: {
              keeperTurnCollaboration: {
                branches: [branch],
                partial: false,
                approvalHandoff: { pending: false, turns: [span(laterTurnRef)] },
              },
            },
          })
        }
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 400)

    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())

    // Show internal cards so memory recall & autonomous turn <details> render.
    fireEvent.click(view.getByTestId('chat-display-menu'))
    fireEvent.click(view.getByTestId('chat-toggle-internal'))

    logEl.scrollTop = 0
    fireEvent.scroll(logEl)

    const memoryDetails = await waitFor(() => {
      const el = logEl.querySelector<HTMLDetailsElement>('[data-chat-item-key="message:m-0"] [data-testid="chat-memory-card"]')
      expect(el).not.toBeNull()
      return el!
    })
    const autoDetails = logEl.querySelector<HTMLDetailsElement>('[data-chat-item-key="message:m-0"] [data-testid="chat-autonomous-card"]')!
    expect(memoryDetails.open).toBe(false)
    expect(autoDetails.open).toBe(false)

    // Expand both <details> on row 0.
    memoryDetails.open = true
    fireEvent(memoryDetails, new Event('toggle'))
    autoDetails.open = true
    fireEvent(autoDetails, new Event('toggle'))
    expect(memoryDetails.open).toBe(true)
    expect(autoDetails.open).toBe(true)

    // Expand both delegation controls ("이 턴의 위임 보기" and "동료 답변 보기") on row 1.
    const approvalToggle = await waitFor(() => {
      const btn = Array.from(
        logEl.querySelectorAll<HTMLButtonElement>('[data-chat-item-key="message:m-1"] button[aria-expanded]'),
      ).find((b) => b.textContent?.includes('이 턴의 위임 보기'))
      expect(btn).not.toBeUndefined()
      return btn!
    })
    fireEvent.click(approvalToggle)
    await waitFor(() => expect(approvalToggle.getAttribute('aria-expanded')).toBe('true'))

    const peerBtn = await waitFor(() => {
      const btn = Array.from(
        logEl.querySelectorAll<HTMLButtonElement>('[data-chat-item-key="message:m-1"] button[aria-expanded]'),
      ).find((b) => b.textContent?.includes('동료 답변 보기'))
      expect(btn).not.toBeUndefined()
      return btn!
    })
    fireEvent.click(peerBtn)
    await waitFor(() => expect(logEl.textContent).toContain('Peer reply survived scroll'))

    // Move focus to composer and scroll far down so rows 0 & 1 actually unmount.
    const composer = screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    composer.focus()
    logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
    fireEvent.scroll(logEl)
    await waitFor(() => {
      expect(view.queryByText('Transcript line 59')).not.toBeNull()
      expect(logEl.querySelector('[data-chat-item-key="message:m-0"]')).toBeNull()
      expect(logEl.querySelector('[data-chat-item-key="message:m-1"]')).toBeNull()
    })

    // Scroll back to top: remounted rows must preserve all expanded disclosures!
    logEl.scrollTop = 0
    fireEvent.scroll(logEl)
    await waitFor(() => {
      const remountedMem = logEl.querySelector<HTMLDetailsElement>('[data-chat-item-key="message:m-0"] [data-testid="chat-memory-card"]')
      const remountedAuto = logEl.querySelector<HTMLDetailsElement>('[data-chat-item-key="message:m-0"] [data-testid="chat-autonomous-card"]')
      const remountedApproval = Array.from(
        logEl.querySelectorAll<HTMLButtonElement>('[data-chat-item-key="message:m-1"] button[aria-expanded]'),
      ).find((b) => b.textContent?.includes('이 턴의 위임 접기'))
      expect(remountedMem?.open).toBe(true)
      expect(remountedAuto?.open).toBe(true)
      expect(remountedApproval?.getAttribute('aria-expanded')).toBe('true')
      expect(logEl.textContent).toContain('Peer reply survived scroll')
    })

    // Switching Keepers clears hoisted expansion state.
    view.rerender(html`<${KeeperChatTab} keeper=${otherKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByText('nova과(와) 대화를 시작하세요.')).not.toBeNull())
    view.rerender(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())
    logEl.scrollTop = 0
    fireEvent.scroll(logEl)
    await waitFor(() => {
      const resetMem = logEl.querySelector<HTMLDetailsElement>('[data-chat-item-key="message:m-0"] [data-testid="chat-memory-card"]')
      const resetAuto = logEl.querySelector<HTMLDetailsElement>('[data-chat-item-key="message:m-0"] [data-testid="chat-autonomous-card"]')
      const resetApproval = Array.from(
        logEl.querySelectorAll<HTMLButtonElement>('[data-chat-item-key="message:m-1"] button[aria-expanded]'),
      ).find((b) => b.textContent?.includes('이 턴의 위임 보기'))
      expect(resetMem?.open).toBe(false)
      expect(resetAuto?.open).toBe(false)
      expect(resetApproval?.getAttribute('aria-expanded')).toBe('false')
      expect(logEl.textContent).not.toContain('Peer reply survived scroll')
    })
  })

  it('bridges VirtualRowPinContext into markdown createIsland roots so inline alphatex playback and activated YouTube embeds stay pinned offscreen', async () => {
    const messages = makeHistoryMessages(0, 60, (index) => {
      if (index === 0) {
        return {
          content: 'Inline score:\n\n```alphatex\n\\title "Test Riff" \\tempo 120 . 0.6 2.6 3.6 0.5\n```',
        }
      }
      if (index === 1) {
        return {
          content: 'Inline video:\n\n![[youtube:dQw4w9WgXcQ]]',
        }
      }
      return {}
    })

    class FakeAudioContext {
      readonly sampleRate = 44_100
      readonly destination = {}
      currentTime = 0
      async resume() {}
      async close() {}
      createBuffer(channels: number, frames: number) {
        const data = Array.from({ length: channels }, () => new Float32Array(frames))
        return { getChannelData: (channel: number) => data[channel]! }
      }
      createBufferSource() {
        return { buffer: null, onended: null, connect() {}, disconnect() {}, start() {}, stop() {} }
      }
    }
    vi.stubGlobal('AudioContext', FakeAudioContext)
    vi.spyOn(window, 'setInterval').mockImplementation((() => 1) as unknown as typeof window.setInterval)
    vi.spyOn(window, 'clearInterval').mockImplementation(() => {})

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const parsed = new URL(url, window.location.origin)
      if (parsed.pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages, has_more: false, next_cursor: null })
      }
      if (url.includes('sonivox.sf2')) {
        return new Response(SOUND_FONT_BYTES, { status: 200, headers: { 'Content-Type': 'application/octet-stream' } })
      }
      return Response.json({ messages: [], operations: [], rows: [] })
    }))

    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const logEl = view.getByLabelText('Keeper 대화 기록') as HTMLDivElement
    attachVirtualizedBox(logEl, 400)

    await waitFor(() => expect(view.queryByTestId('keeper-chat-virtual-inner')).not.toBeNull())
    logEl.scrollTop = 0
    fireEvent.scroll(logEl)

    // Start playback inside the markdown `createIsland` for ```alphatex on row 0.
    const playBtn = await waitFor(() => {
      const btn = logEl.querySelector<HTMLButtonElement>(
        '[data-chat-item-key="message:m-0"] .rich-code-preview[data-kind="alphatex"] button[aria-label="악보 재생"]',
      )
      expect(btn).not.toBeNull()
      return btn!
    }, { timeout: 10_000 })
    fireEvent.click(playBtn)
    await waitFor(() => expect(playBtn.getAttribute('aria-label')).toBe('일시정지'))

    // Activate the markdown `createIsland` YouTube embed on row 1.
    const ytBtn = await waitFor(() => {
      const btn = logEl.querySelector<HTMLButtonElement>('[data-chat-item-key="message:m-1"] [data-testid="youtube-play-btn"]')
      expect(btn).not.toBeNull()
      return btn!
    })
    fireEvent.click(ytBtn)
    await waitFor(() => {
      expect(logEl.querySelector('[data-chat-item-key="message:m-1"] iframe.att-youtube-iframe')).not.toBeNull()
    })

    // Move focus to composer and scroll >40 rows away to the tail: both island rows stay mounted!
    const composer = screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    composer.focus()
    logEl.scrollTop = logEl.scrollHeight - logEl.clientHeight
    fireEvent.scroll(logEl)
    await waitFor(() => expect(view.queryByText('Transcript line 59')).not.toBeNull())

    expect(
      logEl.querySelector('[data-chat-item-key="message:m-0"] .rich-code-preview[data-kind="alphatex"]'),
    ).not.toBeNull()
    expect(
      logEl.querySelector('[data-chat-item-key="message:m-1"] iframe.att-youtube-iframe'),
    ).not.toBeNull()

    // Stopping AlphaTex playback releases row 0's pin while row 1's active YouTube embed stays pinned.
    const stopBtn = logEl.querySelector<HTMLButtonElement>(
      '[data-chat-item-key="message:m-0"] button[aria-label="정지"]',
    )!
    fireEvent.click(stopBtn)
    await waitFor(() => expect(logEl.querySelector('[data-chat-item-key="message:m-0"]')).toBeNull())
    expect(
      logEl.querySelector('[data-chat-item-key="message:m-1"] iframe.att-youtube-iframe'),
    ).not.toBeNull()
  })
})
