// @vitest-environment jsdom

import { storedUpload } from '../../test-support/attachment-upload'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { runFinished, runStarted } from '../../test-support/keeper-run-frames'
import { decodeKeeperChatEvent } from '../../schemas/sse'
import type { AttachmentRef } from '../../api/attachments'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { dedupeHistoryToolRows, groupTranscriptEntries, parseChatMessageBlocks, shouldRenderChatEntry, DEFAULT_CHAT_BLOCK_PREFS } from './chat-blocks'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { decodeHistoryRow } from './chat-history-api'
import { toolAttachmentReceived, toolResultReady, toolStarted } from './chat-live-tools'
import { streamKeeperChat } from './chat-stream'
import { createChatStreamFrameDispatcher } from './chat-stream-frames'
import { buildChatStreamRequestBody } from './chat-submit'
import type { KeeperRosterItem, KeeperWaitingInventoryData } from './types'

const PNG_BYTES = Uint8Array.from(
  atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII='),
  (c) => c.charCodeAt(0),
)
const SHA_USER = '1'.repeat(64)
const ATT_USER: AttachmentRef = {
  id: `att_${SHA_USER}`,
  attachment_id: `att_${SHA_USER}`,
  sha256: SHA_USER,
  url: `/api/v1/attachments/att_${SHA_USER}`,
  mime_type: 'image/png',
  kind: 'image',
  bytes: 2048,
  width: 800,
  height: 600,
  filename: 'user-shot.png',
  origin: 'user_upload',
  created_at_unix: 1777100001.25,
  retention: 'durable',
}

const SHA_TOOL = '2'.repeat(64)
const ATT_TOOL: AttachmentRef = {
  id: `att_${SHA_TOOL}`,
  attachment_id: `att_${SHA_TOOL}`,
  sha256: SHA_TOOL,
  url: `/api/v1/attachments/att_${SHA_TOOL}`,
  mime_type: 'image/png',
  kind: 'image',
  bytes: 4096,
  width: 1280,
  height: 720,
  filename: 'browser-capture.png',
  origin: 'tool_capture',
  created_at_unix: 1777100002.5,
  retention: 'ephemeral',
}

const SHA_GEN = '3'.repeat(64)
const ATT_GEN: AttachmentRef = {
  id: `att_${SHA_GEN}`,
  attachment_id: `att_${SHA_GEN}`,
  sha256: SHA_GEN,
  url: `/api/v1/attachments/att_${SHA_GEN}`,
  mime_type: 'image/webp',
  kind: 'image',
  bytes: 8192,
  width: 1024,
  height: 1024,
  filename: 'generated.webp',
  origin: 'model_generated',
  created_at_unix: 1777100003.75,
  retention: 'durable',
}

function makeKeeper(): KeeperRosterItem {
  return {
    name: 'vision-keeper',
    ownership: { kind: 'operator' },
    status: 'online',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'active',
    runtime_id: 'openai.gpt-4o',
    sandbox_profile: null,
    group: 'core',
    context_ratio: 0.25,
    context_tokens: 32000,
    context_max: 128000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 4,
    candle_balance_milli: null,
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
  }
}

// Render the real chat readers. A malformed waiting inventory creates an
// independent alert, which an attachment test must not silently filter out.
function emptyChatRead(pathname: string): Response {
  if (pathname.endsWith('/waiting-inventory')) {
    return Response.json({ total_row_count: 0, oldest_age_seconds: null, rows: [] } satisfies KeeperWaitingInventoryData)
  }
  if (pathname.endsWith('/chat/operations')) {
    return Response.json({ schema: 'masc.keeper_chat_operations_page.v1', operations: [], next_cursor: null })
  }
  if (pathname.endsWith('/chat/history/page')) {
    return Response.json({ messages: [], has_more: false, next_cursor: null })
  }
  return Response.json({ rows: [] })
}

beforeEach(() => {
  bumpSessionEpoch()
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
})

afterEach(() => {
  cleanup()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

describe('Keeper Chat upload-first request body, history decoding, and live KEEPER_ATTACHMENT SSE', () => {
  it('builds upload-first user_blocks + lightweight attachments without inline base64', () => {
    const withText = buildChatStreamRequestBody({
      keeper: 'vision-keeper',
      message: '이 화면을 분석해줘',
      operationId: 'op-att-1',
      mode: { kind: 'queue' },
      attachments: [ATT_USER],
    })
    expect(withText.user_blocks).toEqual([
      { type: 'text', text: '이 화면을 분석해줘' },
      { type: 'attachment', attachment_id: ATT_USER.attachment_id },
    ])
    expect(withText.attachments).toEqual([
      {
        attachment_id: ATT_USER.attachment_id,
        id: ATT_USER.id,
        url: ATT_USER.url,
        mime_type: 'image/png',
        kind: 'image',
        bytes: 2048,
        width: 800,
        height: 600,
        filename: 'user-shot.png',
      },
    ])
    expect(JSON.stringify(withText)).not.toContain('"data":')

    // Attachment-only send omits empty text block
    const attOnly = buildChatStreamRequestBody({
      keeper: 'vision-keeper',
      message: '   ',
      operationId: 'op-att-2',
      mode: { kind: 'queue' },
      attachments: [ATT_USER],
    })
    expect(attOnly.user_blocks).toEqual([
      { type: 'attachment', attachment_id: ATT_USER.attachment_id },
    ])
  })

  it('decodes and deduplicates user, tool, and assistant attachments from history rows and preserves tool screenshots across dedupeHistoryToolRows', () => {
    const userRow = decodeHistoryRow({
      id: 'row-u1',
      role: 'user',
      content: '',
      ts: 100,
      attachments: [ATT_USER],
      blocks: [{ t: 'attachment', attachment_id: ATT_USER.attachment_id, url: ATT_USER.url, mime_type: 'image/png', kind: 'image' }],
    })!
    expect(userRow.attachments).toHaveLength(1)
    expect(userRow.attachments?.[0]?.filename).toBe('user-shot.png')
    // Attachment-only user row must render even with empty content
    expect(shouldRenderChatEntry(userRow, parseChatMessageBlocks(userRow), DEFAULT_CHAT_BLOCK_PREFS)).toBe(true)

    const toolRow = decodeHistoryRow({
      id: 'row-t1',
      role: 'tool',
      content: '{"url":"https://example.com"}',
      tool_call_name: 'masc_browser_screenshot',
      execution_id: 'exec-shot-1',
      ts: 101,
      attachments: [ATT_TOOL],
    })!
    const assistantRow = decodeHistoryRow({
      id: 'row-a1',
      role: 'assistant',
      content: '화면을 확인했습니다.',
      ts: 102,
      blocks: [
        { t: 'trace', trace: [{ kind: 'tool', name: 'masc_browser_screenshot', execution_id: 'exec-shot-1', status: 'ok' }] },
        { t: 'attachment', ...ATT_GEN },
      ],
    })!

    const deduped = dedupeHistoryToolRows([userRow, toolRow, assistantRow])
    expect(deduped).toHaveLength(2)
    const enrichedAssistant = deduped[1]!
    expect(enrichedAssistant.attachments?.map((a) => a.attachment_id)).toEqual([
      ATT_GEN.attachment_id,
      ATT_TOOL.attachment_id,
    ])
    expect(enrichedAssistant.toolCalls?.[0]?.attachments?.map((a) => a.attachment_id)).toEqual([
      ATT_TOOL.attachment_id,
    ])

    // Standalone tool row with attachment is never collapsed into a text-only tool_group
    const standaloneTool = decodeHistoryRow({
      id: 'row-t2',
      role: 'tool',
      content: '{"ok":true}',
      tool_call_name: 'keeper_generate_image',
      execution_id: 'exec-standalone',
      ts: 103,
      attachments: [ATT_TOOL],
    })!
    const grouped = groupTranscriptEntries([{ msg: standaloneTool, blocks: parseChatMessageBlocks(standaloneTool) }])
    expect(grouped[0]?.kind).toBe('message')
  })

  it('dispatches canonical KEEPER_ATTACHMENT events (user, tool, assistant) with response ownership and compat KEEPER_MEDIA_DELTA', async () => {
    const legacyMedia = `/api/v1/media/${'f'.repeat(64)}`
    const events = [
      { type: 'CUSTOM', name: 'masc.KEEPER_ATTACHMENT', value: { ...ATT_USER, role: 'user' } },
      { type: 'CUSTOM', name: 'masc.KEEPER_ATTACHMENT', value: { ...ATT_TOOL, role: 'tool', tool_call_id: 'tc-1' } },
      {
        type: 'CUSTOM',
        name: 'masc.KEEPER_ATTACHMENT',
        value: { ...ATT_GEN, role: 'assistant', block_index: 0, response: { content_generation: 2, stream_scope: 1 } },
      },
      // Stale response generation must be ignored
      {
        type: 'CUSTOM',
        name: 'masc.KEEPER_ATTACHMENT',
        value: {
          attachment_id: `att_${'9'.repeat(64)}`,
          url: `/api/v1/attachments/att_${'9'.repeat(64)}`,
          mime_type: 'image/png',
          kind: 'image',
          role: 'assistant',
          response: { content_generation: 1, stream_scope: 1 },
        },
      },
      {
        type: 'CUSTOM',
        name: 'masc.KEEPER_MEDIA_DELTA',
        value: {
          index: 0,
          media_type: 'image/png',
          source_type: 'base64',
          media_ref: legacyMedia,
          response: { content_generation: 2, stream_scope: 1 },
        },
      },
      runFinished(),
    ]

    const onAttachment = vi.fn()
    const onRetainedImages = vi.fn()
    await streamKeeperChat({
      keeper: 'vision-keeper',
      message: 'check',
      operationId: 'op-sse-att',
      mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () => new Response(
        events.map((e) => `data: ${JSON.stringify(e)}\n\n`).join(''),
        { headers: { 'Content-Type': 'text/event-stream' } },
      )),
      callbacks: { onAttachment, onRetainedImages },
    })

    expect(onAttachment).toHaveBeenCalledTimes(3)
    expect(onAttachment.mock.calls.map(([ev]) => [ev.role, ev.attachment.attachment_id, ev.toolCallId])).toEqual([
      ['user', ATT_USER.attachment_id, undefined],
      ['tool', ATT_TOOL.attachment_id, 'tc-1'],
      ['assistant', ATT_GEN.attachment_id, undefined],
    ])
    expect(onRetainedImages).toHaveBeenCalledWith([
      { path: legacyMedia, workspaceEpoch: currentSessionEpoch() },
    ])
  })

  it('keeps a delayed attachment on its own result when a provider reuses a call id and a file', async () => {
    let tools = toolStarted([], 'first', 'reused', 'occ:0:0')
    tools = toolResultReady(tools, {
      executionId: 'done', toolCallId: 'reused', streamKey: 'occ:0:0', isError: false,
    })
    tools = toolStarted(tools, 'second', 'reused', 'occ:1:0')
    tools = toolStarted(tools, 'anonymous', undefined, 'occ:1:1')
    const file = { ...ATT_TOOL, role: 'tool', tool_call_id: 'reused' }
    const first = { ...file, toolStreamScope: 0, toolCallBlockIndex: 0 }
    const values = [
      file,
      first,
      first,
      { ...file, toolStreamScope: 1, toolCallBlockIndex: 0 },
      { ...ATT_TOOL, role: 'tool', toolStreamScope: 1, toolCallBlockIndex: 1 },
    ]
    const frames = values.map(value => ({ type: 'CUSTOM', name: 'masc.KEEPER_ATTACHMENT', value }))
    const seen: (string | undefined)[] = []
    const cards: string[][] = []
    await streamKeeperChat({
      keeper: 'vision-keeper',
      message: 'files',
      operationId: 'op-tool-files',
      mode: { kind: 'queue' },
      fetchImpl: vi.fn(async () => new Response(
        [...frames, runFinished()].map(frame => `data: ${JSON.stringify(frame)}\n\n`).join(''),
        { headers: { 'Content-Type': 'text/event-stream' } },
      )),
      callbacks: {
        onAttachment: event => {
          seen.push(event.streamKey)
          tools = toolAttachmentReceived(tools, event)
          cards.push(tools.filter(tool => tool.attachments?.length).map(tool => tool.name))
        },
      },
    })
    expect(seen).toEqual([undefined, 'occ:0:0', 'occ:1:0', 'occ:1:1'])
    expect(cards).toEqual([[], ['first'], ['first', 'second'], ['first', 'second', 'anonymous']])
    expect(tools.map(tool => tool.attachments?.map(a => a.attachment_id))).toEqual(
      tools.map(() => [ATT_TOOL.attachment_id]),
    )
    expect(tools.map(tool => tool.status)).toEqual(['completed', 'running', 'running'])
  })

  it('lets the new attempt return the same file without replaying a retired response or the upload', () => {
    const shown: string[] = []
    const { dispatch } = createChatStreamFrameDispatcher({
      operationId: 'op-retry', startEpoch: currentSessionEpoch(),
      callbacks: {
        onAttemptStarted: () => shown.push('restart'),
        onAttachment: event => shown.push(event.role),
      },
    })
    const file = (value: object) => dispatch({ type: 'CUSTOM', name: 'masc.KEEPER_ATTACHMENT', value })
    const generated = (generation: number) => file({
      ...ATT_GEN, role: 'assistant', response: { content_generation: generation, stream_scope: 0 },
    })
    file({ ...ATT_USER, role: 'user' })
    generated(1)
    dispatch({ type: 'CUSTOM', name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED', value: { attempt_index: 2 } })
    file({ ...ATT_USER, role: 'user' })
    generated(1)
    expect(shown).toEqual(['user', 'assistant', 'restart'])
    generated(2)
    generated(2)
    expect(shown).toEqual(['user', 'assistant', 'restart', 'assistant'])
  })

  it('rejects an incomplete tool position or a position on a non-tool attachment', () => {
    for (const fields of [
      { role: 'tool', toolStreamScope: 0 },
      { role: 'tool', toolCallBlockIndex: 0 },
      { role: 'tool', toolStreamScope: 0, toolCallBlockIndex: -1 },
      { role: 'assistant', toolStreamScope: 0, toolCallBlockIndex: 0 },
      { role: 'user', toolStreamScope: 0, toolCallBlockIndex: 0 },
    ]) {
      expect(() => decodeKeeperChatEvent({
        type: 'CUSTOM', name: 'masc.KEEPER_ATTACHMENT', value: { ...ATT_TOOL, ...fields },
      })).toThrow()
    }
  })

  it('uploads pasted image, sends user_blocks + attachments, renders optimistic user image and live KEEPER_ATTACHMENT in KeeperChatTab', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let chatPostBody: Record<string, unknown> | null = null
    const mockFetch = vi.fn<typeof fetch>(async (input, init) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/api/v1/attachments' && init?.method === 'POST') {
        return storedUpload(init, ATT_USER)
      }
      if (url.pathname.startsWith('/api/v1/attachments/')) {
        return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      if (url.pathname === '/api/v1/keepers/chat/stream' && init?.method === 'POST') {
        chatPostBody = JSON.parse(String(init.body)) as Record<string, unknown>
        const sseEvents = [
          runStarted({ operationId: String(chatPostBody.request_id), state: 'Running', queuedCount: 0 }),
          { type: 'TEXT_MESSAGE_CONTENT', delta: '이미지를 생성했습니다.', response: { content_generation: 1, stream_scope: 0 } },
          { type: 'CUSTOM', name: 'masc.KEEPER_ATTACHMENT', value: { ...ATT_GEN, role: 'assistant', response: { content_generation: 1, stream_scope: 0 } } },
          runFinished(),
        ]
        return new Response(
          sseEvents.map((e) => `data: ${JSON.stringify(e)}\n\n`).join(''),
          { status: 200, headers: { 'Content-Type': 'text/event-stream' } },
        )
      }
      if (url.pathname.includes('/chat/history/page')) {
        return new Response(JSON.stringify({
          messages: chatPostBody
            ? [
                { id: 'persisted-u', role: 'user', content: '봐줘', ts: 100, attachments: [ATT_USER] },
                { id: 'persisted-a', role: 'assistant', content: '이미지를 생성했습니다.', ts: 101, attachments: [ATT_GEN] },
              ]
            : [],
          has_more: false,
          next_cursor: null,
        }), { headers: { 'Content-Type': 'application/json' } })
      }
      return emptyChatRead(url.pathname)
    })
    vi.stubGlobal('fetch', mockFetch)

    const view = render(html`<${KeeperChatTab} keeper=${makeKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    // Paste an image into the composer
    const pasted = new File([PNG_BYTES], 'user-shot.png', { type: 'image/png' })
    fireEvent.paste(view.getByTestId('attachment-composer'), {
      clipboardData: {
        items: [{ kind: 'file', getAsFile: () => pasted }],
        files: [pasted],
      },
    })
    await view.findByText('user-shot.png')
    await waitFor(() => {
      expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready')
    })

    // Type text and submit
    const textarea = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: '봐줘' } })
    fireEvent.click(view.getByRole('button', { name: '보내기 ↵' }))

    await waitFor(() => {
      expect(chatPostBody).not.toBeNull()
    })
    expect(chatPostBody!.user_blocks).toEqual([
      { type: 'text', text: '봐줘' },
      { type: 'attachment', attachment_id: ATT_USER.attachment_id },
    ])
    expect(chatPostBody!.attachments).toHaveLength(1)
    expect(JSON.stringify(chatPostBody)).not.toContain('"data":')

    // Both user attachment and assistant generated image render via AttachmentGallery
    await waitFor(() => {
      const galleries = view.container.querySelectorAll('[data-testid="attachment-gallery"]')
      expect(galleries.length).toBeGreaterThanOrEqual(2)
    })
    expect(view.container.querySelector(`[data-attachment-id="${ATT_USER.attachment_id}"]`)).not.toBeNull()
    expect(view.container.querySelector(`[data-attachment-id="${ATT_GEN.attachment_id}"]`)).not.toBeNull()
  })

  it('blocks attachments and chat actions for Player and non-owner Person Keeper sessions', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(JSON.stringify({ rows: [] }), { headers: { 'Content-Type': 'application/json' } }),
    )
    vi.stubGlobal('fetch', fetchMock)

    // D2: Player cannot access Keeper chat or upload attachments
    authSession.value = makePlayerSession()
    const playerView = render(html`<${KeeperChatTab} keeper=${makeKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    expect(playerView.queryByTestId('attachment-composer')).toBeNull()
    expect(playerView.queryByTestId('keeper-chat-access-denied')).not.toBeNull()
    expect(fetchMock).not.toHaveBeenCalled()
    playerView.unmount()

    // D4: Admin inspecting another user's Person Keeper is denied private chat & uploads
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'admin-1' })
    const otherPersonKeeper: KeeperRosterItem = {
      ...makeKeeper(),
      ownership: { kind: 'person', ownerAccountId: 'alice-1' },
    }
    const adminOnPersonView = render(html`<${KeeperChatTab} keeper=${otherPersonKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    expect(adminOnPersonView.queryByTestId('attachment-composer')).toBeNull()
    expect(adminOnPersonView.queryByTestId('keeper-chat-owner-only')).not.toBeNull()
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('keeps what is written to each Keeper while its chat is away, until the session ends', async () => {
    const file = new File(['%PDF-1.4'], 'note.pdf', { type: 'application/pdf' })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { pathname } = new URL(String(input), window.location.origin)
      return pathname === '/api/v1/attachments'
        ? storedUpload(init, { attachment_id: ATT_USER.attachment_id, filename: file.name, mime_type: file.type, kind: 'document' })
        : emptyChatRead(pathname)
    }))
    const open = (name: string) =>
      render(html`<${KeeperChatTab} keeper=${{ ...makeKeeper(), name }} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const written = () => screen.getByLabelText<HTMLTextAreaElement>(KEEPER_CHAT_INPUT_LABEL).value
    const chip = () => screen.queryByTestId('attachment-chip')?.getAttribute('data-status')
    const asksBeforeLeaving = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }))

    const scout = open('scout')
    expect(asksBeforeLeaving()).toBe(false)
    fireEvent.input(screen.getByLabelText(KEEPER_CHAT_INPUT_LABEL), { target: { value: 'not sent yet' } })
    fireEvent.drop(screen.getByTestId('attachment-composer'), { dataTransfer: { files: [file], types: ['Files'] } })
    await waitFor(() => expect(chip()).toBe('ready'))
    scout.unmount()

    const reviewer = open('reviewer')
    expect(written()).toBe('')
    expect(chip()).toBeUndefined()
    reviewer.unmount()
    expect(asksBeforeLeaving()).toBe(true)

    open('scout')
    expect(written()).toBe('not sent yet')
    expect(chip()).toBe('ready')
    act(() => { bumpSessionEpoch() })
    expect(written()).toBe('')
    expect(chip()).toBeUndefined()
    expect(asksBeforeLeaving()).toBe(false)
  })

  it('waits for an upload before it sends, and brings the file back when the server refuses the message', async () => {
    const shown = new Set<string>()
    vi.stubGlobal('URL', Object.assign(class extends URL {}, {
      createObjectURL: () => {
        const url = `blob:${crypto.randomUUID()}`
        shown.add(url)
        return url
      },
      revokeObjectURL: (url: string) => shown.delete(url),
    }))
    let finishUpload!: () => void
    const upload = new Promise<void>((finish) => { finishUpload = finish })
    let chatPostCount = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { pathname } = new URL(String(input), window.location.origin)
      if (pathname === '/api/v1/attachments') {
        await upload
        return storedUpload(init, ATT_USER)
      }
      if (pathname === '/api/v1/keepers/chat/stream') {
        chatPostCount += 1
        return Response.json({ error: 'refused' }, { status: 403 })
      }
      return emptyChatRead(pathname)
    }))
    const view = render(html`<${KeeperChatTab} keeper=${makeKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.drop(view.getByTestId('attachment-composer'), {
      dataTransfer: { files: [new File([PNG_BYTES], 'shot.png', { type: 'image/png' })], types: ['Files'] },
    })
    const send = () => fireEvent.click(view.getByRole('button', { name: '보내기 ↵' }))
    const status = () => view.queryByTestId('attachment-chip')?.getAttribute('data-status')
    expect(status()).toBe('uploading')
    send()
    fireEvent.keyDown(view.getByLabelText(KEEPER_CHAT_INPUT_LABEL), { key: 'Enter' })
    const progress = view.getByTestId('attachment-composer').querySelector('[aria-live="polite"]')
    expect(progress?.textContent?.trim()).toBeTruthy()
    expect(view.queryByRole('alert')).toBeNull()
    expect(chatPostCount).toBe(0)

    finishUpload()
    await waitFor(() => expect(status()).toBe('ready'))
    expect(progress?.textContent?.trim()).toBe('')
    expect(view.queryByRole('alert')).toBeNull()
    expect(chatPostCount).toBe(0)
    send()
    await view.findByText('refused', { exact: false })
    expect(chatPostCount).toBe(1)
    expect(status()).toBe('ready')
    expect(shown).toContain(view.getByTestId('attachment-chip').querySelector('img')!.src)
  })

  it.each(['retry', 'remove'])('blocks all sends until the user resolves an upload failure (%s)', async (action) => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const uploads: (string | null)[] = []
    const chats: { attachments?: unknown[] }[] = []
    const mockFetch = vi.fn<typeof fetch>(async (input, init) => {
      const url = new URL(String(input), window.location.origin)
      if (url.pathname === '/api/v1/attachments' && init?.method === 'POST') {
        uploads.push(new Headers(init.headers).get('X-Masc-Upload-Id'))
        if (uploads.length === 2) return storedUpload(init, ATT_USER)
        return new Response(JSON.stringify({ ok: false, error: 'upload failed' }), {
          status: 500,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.pathname === '/api/v1/keepers/chat/stream' && init?.method === 'POST') {
        chats.push(JSON.parse(String(init.body)))
        return Response.json({ error: 'refused' }, { status: 403 })
      }
      return emptyChatRead(url.pathname)
    })
    vi.stubGlobal('fetch', mockFetch)

    const view = render(html`<${KeeperChatTab} keeper=${makeKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    const pasted = new File([PNG_BYTES], 'broken.png', { type: 'image/png' })
    fireEvent.paste(view.getByTestId('attachment-composer'), {
      clipboardData: {
        items: [{ kind: 'file', getAsFile: () => pasted }],
        files: [pasted],
      },
    })

    await waitFor(() => {
      expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('error')
    })

    const textarea = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(textarea, { target: { value: '실패한 첨부와 함께 전송 시도' } })

    expect(view.getByRole('alert')).toBe(view.getByTestId('attachment-error-blocker'))
    const retry = view.getByRole('button', { name: 'broken.png 재시도' })
    const remove = view.getByRole('button', { name: 'broken.png 첨부 제거' })

    // No way of sending may go through or clear the failed chip
    fireEvent.click(view.getByRole('button', { name: '보내기 ↵' }))
    fireEvent.click(view.getByRole('button', { name: '끼어들기 ⌘↵' }))
    fireEvent.keyDown(textarea, { key: 'Enter' })
    expect(chats).toHaveLength(0)
    expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('error')
    expect(textarea.value).toBe('실패한 첨부와 함께 전송 시도')
    expect(view.getByRole('alert')).toBe(view.getByTestId('attachment-error-blocker'))
    fireEvent.click(action === 'retry' ? retry : remove)
    if (action === 'retry') {
      await waitFor(() => expect(view.getByTestId('attachment-chip').dataset.status).toBe('ready'))
      expect(uploads).toHaveLength(2)
      expect(uploads[1]).not.toBe(uploads[0])
    } else {
      expect(view.queryByTestId('attachment-chip')).toBeNull()
      expect(uploads).toHaveLength(1)
    }
    expect(view.queryByRole('alert')).toBeNull()
    expect(textarea.value).toBe('실패한 첨부와 함께 전송 시도')
    expect(chats).toHaveLength(0)
    fireEvent.click(view.getByRole('button', { name: '보내기 ↵' }))
    await waitFor(() => expect(chats).toHaveLength(1))
    expect(chats[0]!.attachments ?? []).toHaveLength(action === 'retry' ? 1 : 0)
  })
})
