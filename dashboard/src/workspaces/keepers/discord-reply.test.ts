// @vitest-environment jsdom
import { storedUpload } from '../../test-support/attachment-upload'
import { graphqlOperation } from '../../test-support/graphql-request'
import { webcrypto } from 'node:crypto'
import { authSession, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { render, act } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ObserverFrame } from '../../core/observer'
import { DiscordReplyPanel } from './discord-reply-panel'
import { decodeHistoryRow } from './chat-history-api'
import { discordReplyBody, discordVoiceSource, readDiscordOperator, requestDiscordReply, type DiscordReplyTarget } from './discord-reply'

const frameListeners = new Set<(frame: ObserverFrame) => void>()
const reconnectListeners = new Set<() => void>()

vi.mock('../../core/observer', async () => {
  const actual = await vi.importActual<typeof import('../../core/observer')>('../../core/observer')
  return {
    ...actual,
    subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
      frameListeners.add(listener)
      return () => { frameListeners.delete(listener) }
    },
    subscribeObserverReconnect: (listener: () => void) => {
      reconnectListeners.add(listener)
      return () => { reconnectListeners.delete(listener) }
    },
  }
})

/** The observer frame the server sends when the receipt of [operationId] settles. */
function settled(operationId: string, keeperName = 'keeper'): ObserverFrame {
  const data = {
    type: 'workspace_dataset_changed',
    dataset: 'dashboard_observation',
    topic: 'discord_reply',
    scope: ['operation', { keeper_name: keeperName, operation_id: operationId }],
  }
  return { id: null, event: 'message', data, raw: JSON.stringify(data) }
}

async function emit(frame: ObserverFrame) {
  await act(async () => { for (const listener of frameListeners) listener(frame) })
}

async function reconnect() {
  await act(async () => { for (const listener of reconnectListeners) listener() })
}

const target: DiscordReplyTarget = {
  keeperName: 'keeper',
  chatId: 'local-chat-row-1',
  origin: { guildId: '100', channelId: '200', messageId: '300' },
}
const workspace = { base_path: '/workspace', masc_root: '/workspace/.masc' }

function json(value: unknown, status: number): Response {
  return new Response(JSON.stringify(value), { status, headers: { 'content-type': 'application/json' } })
}

function receipt(operationId: string, data: Record<string, unknown>): Record<string, unknown> {
  return {
    operation_id: operationId,
    keeper_name: target.keeperName,
    chat_id: target.chatId,
    channel_id: target.origin.channelId,
    original_message_id: target.origin.messageId,
    ...data,
  }
}

let container: HTMLDivElement

function button(name: string): HTMLButtonElement {
  const found = Array.from(container.querySelectorAll('button')).find(el => el.textContent?.trim() === name)
  if (!found) throw new Error(`Missing action ${name}`)
  return found
}

async function mount() {
  await act(async () => {
    render(html`<${DiscordReplyPanel} target=${target} authority=${{ actor: "local-admin", epoch: currentSessionEpoch(), workspace }} onClose=${() => {}} />`, { container })
  })
}

async function submitText(text: string, label = 'Discord로 보내기') {
  const input = container.querySelector('textarea')!
  await act(async () => {
    input.value = text
    input.dispatchEvent(new Event('input', { bubbles: true }))
  })
  await act(async () => { button(label).click() })
}

const attachmentId = (n: number) => `att_${n.toString(16).padStart(64, '0')}`


async function pick(...names: string[]) {
  const picker = container.querySelector<HTMLInputElement>('input[type="file"]')!
  const picked = names.map(name => new File([name], name, {
    type: name.endsWith('.mid') ? 'audio/midi' : 'application/pdf',
  }))
  await act(async () => {
    Object.defineProperty(picker, 'files', { value: picked, configurable: true })
    picker.dispatchEvent(new Event('change', { bubbles: true }))
  })
}

const sendButton = () => button('Discord로 보내기')

// Answers uploads with a new id each time and hands every reply request to [reply].
function server(reply: (path: string, body: Record<string, unknown>) => Response) {
  let uploads = 0
  const fetch = vi.fn(async (path: string, init: RequestInit) => {
    if (path.endsWith('/api/v1/attachments/limits')) return new Response(null, { status: 404 })
    if (path.endsWith('/api/v1/attachments')) {
      const midi = init.body instanceof Blob && init.body.type === 'audio/midi'
      return storedUpload(init, { attachment_id: attachmentId(++uploads),
        mime_type: midi ? 'audio/midi' : 'application/pdf', kind: midi ? 'audio' : 'document' })
    }
    return reply(path, JSON.parse(init.body as string))
  })
  vi.stubGlobal('fetch', fetch)
  const replies = () => fetch.mock.calls
    .filter(([path]) => path === '/api/v1/keepers/discord/reply')
    .map(([, init]) => JSON.parse(init.body as string) as Record<string, unknown>)
  return { replies }
}

const delivered = (_path: string, body: Record<string, unknown>) =>
  json(receipt(body.operation_id as string, { state: 'delivered', message_id: '500' }), 200)

beforeEach(() => {
  vi.stubGlobal('crypto', webcrypto)
  container = document.createElement('div')
  document.body.append(container)
})

afterEach(() => {
  act(() => render(null, { container }))
  container.remove()
  sessionStorage.clear()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

describe('Dashboard Discord reply', () => {
  it('preserves the exact channel and external ID on a persisted inbound row', () => {
    const row = {
      id: target.chatId,
      role: 'user',
      speaker_authority: 'external',
      surface: {
        kind: 'discord', guild_id: '100', channel_id: '200', channel_name: 'support',
        parent_channel_id: '199', thread_id: '200',
      },
      external_message_id: '300',
    }
    expect(decodeHistoryRow(row)?.discordReplyOrigin).toEqual(target.origin)
    expect(decodeHistoryRow({ ...row, speaker_authority: 'owner' })?.discordReplyOrigin).toBeNull()
    expect(decodeHistoryRow({ ...row, surface: { ...row.surface, thread_id: '201' } })?.discordReplyOrigin).toBeNull()
    expect(decodeHistoryRow({ ...row, surface: { ...row.surface, server_name: 123 } })?.discordReplyOrigin).toBeNull()
    expect(decodeHistoryRow({ ...row, surface: { ...row.surface, channel_name: ['support'] } })?.discordReplyOrigin).toBeNull()
  })

  it('renders the connector origin pill in the DiscordReplyPanel header when supplied', async () => {
    await act(async () => {
      render(
        html`<${DiscordReplyPanel}
          target=${target}
          authority=${{ actor: 'local-admin', epoch: currentSessionEpoch(), workspace }}
          originLabel="Discord · 연구실 · #support"
          onClose=${() => {}}
        />`,
        { container },
      )
    })
    expect(container.querySelector('.kp-msg-head .kp-pill')?.textContent?.trim()).toBe('Discord · 연구실 · #support')
  })

  it('sends only the stored chat row ID and restores the receipt across remount', async () => {
    const send = vi.fn(async (path: string, init: RequestInit) => {
      const body = JSON.parse(init.body as string)
      if (path.endsWith('/status')) {
        return json(receipt(body.operation_id, { state: 'delivered', message_id: '400' }), 200)
      }
      return json(receipt(body.operation_id, { state: 'sending' }), 202)
    })
    vi.stubGlobal('fetch', send)
    await mount()
    await submitText('  이어서 답합니다\n')
    await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(1))
    const [path, init] = send.mock.calls[0]!
    expect(path).toBe('/api/v1/keepers/discord/reply')
    const body = JSON.parse(init.body as string)
    expect(body).toEqual({
      expected_workspace: workspace,
      operation_id: expect.any(String),
      keeper_name: target.keeperName,
      chat_id: target.chatId,
      content: '  이어서 답합니다\n',
    })
    expect(Object.values(sessionStorage).map(value => JSON.parse(value))).toEqual([
      { id: body.operation_id, fingerprint: expect.stringMatching(/^[0-9a-f]{64}$/) },
    ])

    act(() => render(null, { container }))
    await mount()
    await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(2))
    await vi.waitFor(() => expect(container.querySelector('a[href$="/400"]')).not.toBeNull())
    const [statusPath, statusInit] = send.mock.calls[1]!
    expect(statusPath).toBe('/api/v1/keepers/discord/reply/status')
    expect(JSON.parse(statusInit.body as string)).toEqual({
      expected_workspace: workspace,
      operation_id: body.operation_id,
    })
  })

  it('reads a sending receipt when the server announces it settled, not on a timer', async () => {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'setInterval', 'clearInterval'] })
    const statusReads = () => fetch.mock.calls.filter(([path]) => path === '/api/v1/keepers/discord/reply/status').length
    let state = 'sending'
    const fetch = vi.fn(async (path: string, init: RequestInit) => {
      const body = JSON.parse(init.body as string)
      if (path.endsWith('/status')) {
        return json(receipt(body.operation_id, state === 'sending' ? { state } : { state, message_id: '400' }), 200)
      }
      return json(receipt(body.operation_id, { state: 'sending' }), 202)
    })
    vi.stubGlobal('fetch', fetch)
    await mount()
    await submitText('답장')
    await vi.waitFor(() => expect(container.textContent).toContain('Discord 전송 중'))
    const operationId = JSON.parse(fetch.mock.calls[0]![1].body as string).operation_id as string

    await act(async () => { vi.advanceTimersByTime(60_000) })
    expect(statusReads()).toBe(0)

    await emit(settled('another-operation'))
    await emit(settled(operationId, 'another-keeper'))
    expect(statusReads()).toBe(0)

    state = 'delivered'
    await emit(settled(operationId))
    await vi.waitFor(() => expect(container.querySelector('a[href$="/400"]')).not.toBeNull())
    expect(statusReads()).toBe(1)
  })

  it('reads a sending receipt again after the observer reconnects', async () => {
    const fetch = vi.fn(async (path: string, init: RequestInit) => {
      const body = JSON.parse(init.body as string)
      if (path.endsWith('/status')) return json(receipt(body.operation_id, { state: 'outcome_unknown' }), 200)
      return json(receipt(body.operation_id, { state: 'sending' }), 202)
    })
    vi.stubGlobal('fetch', fetch)
    await mount()
    await submitText('답장')
    await vi.waitFor(() => expect(container.textContent).toContain('Discord 전송 중'))

    await reconnect()
    await vi.waitFor(() => expect(container.textContent).toContain('Discord 전송 여부를 확인할 수 없습니다.'))
    expect(fetch.mock.calls.map(([path]) => path)).toEqual([
      '/api/v1/keepers/discord/reply',
      '/api/v1/keepers/discord/reply/status',
    ])
  })

  it('spends a reconnect that came while no reply was out instead of reading after the next send', async () => {
    const fetch = vi.fn(async (_path: string, init: RequestInit) =>
      json(receipt(JSON.parse(init.body as string).operation_id, { state: 'sending' }), 202))
    vi.stubGlobal('fetch', fetch)
    await mount()
    await reconnect()
    await submitText('답장')
    await vi.waitFor(() => expect(container.textContent).toContain('Discord 전송 중'))
    await act(async () => { await Promise.resolve() })
    expect(fetch.mock.calls.map(([path]) => path)).toEqual(['/api/v1/keepers/discord/reply'])
  })

  it('reads the receipt after the send when the settle announcement came before its answer', async () => {
    let answerSend: (() => void) | null = null
    const fetch = vi.fn(async (path: string, init: RequestInit) => {
      const body = JSON.parse(init.body as string)
      if (path.endsWith('/status')) {
        return json(receipt(body.operation_id, { state: 'delivered', message_id: '400' }), 200)
      }
      return new Promise<Response>(resolve => {
        answerSend = () => resolve(json(receipt(body.operation_id, { state: 'sending' }), 202))
      })
    })
    vi.stubGlobal('fetch', fetch)
    await mount()
    await submitText('답장')
    await vi.waitFor(() => expect(answerSend).not.toBeNull())
    const operationId = JSON.parse(fetch.mock.calls[0]![1].body as string).operation_id as string

    await emit(settled(operationId))
    await act(async () => { answerSend!() })
    await vi.waitFor(() => expect(container.querySelector('a[href$="/400"]')).not.toBeNull())
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it.each(['0', '01', '18446744073709551616', '0x2', '1.2'])('refuses an invalid Discord message ID %s', async message_id => {
    const operationId = 'reply-test'
    server(() => json(receipt(operationId, { state: 'delivered', message_id }), 200))
    const result = await requestDiscordReply(workspace, target, operationId, { kind: 'status' }, new AbortController().signal)
    expect(result.ok).toBe(false)
  })

  it('preserves every digit of the largest Discord message ID', async () => {
    const operationId = 'reply-test'
    const messageId = '18446744073709551615'
    server(() => json(receipt(operationId, { state: 'delivered', message_id: messageId }), 200))
    const result = await requestDiscordReply(workspace, target, operationId, { kind: 'status' }, new AbortController().signal)
    expect(result).toEqual({ ok: true, value: { state: 'delivered', messageId } })
  })

  it.each(['local_request_refused', 'discord_rejected'])('keeps %s in the operator receipt', async reason => {
    const operationId = 'reply-test'
    const outcome = { state: 'refused', reason }
    server(() => json(receipt(operationId, outcome), 200))
    const result = await requestDiscordReply(workspace, target, operationId, { kind: 'status' }, new AbortController().signal)
    expect(result).toEqual({ ok: true, value: outcome })
  })

  it('builds only the bodies the server takes', () => {
    expect(discordReplyBody('  ', [], false)).toBeNull()
    expect(discordReplyBody(' 답장\n', [], false)).toEqual({ kind: 'text', content: ' 답장\n' })
    expect(discordReplyBody('  ', ['att_1'], false)).toEqual({ kind: 'files', content: '', attachmentIds: ['att_1'] })
    expect(discordReplyBody('설명', ['att_1', 'att_2'], false))
      .toEqual({ kind: 'files', content: '설명', attachmentIds: ['att_1', 'att_2'] })
    expect(discordReplyBody('', ['att_1'], true)).toEqual({ kind: 'voice', attachmentId: 'att_1' })
    expect(discordReplyBody('설명', ['att_1'], true)).toBeNull()
    expect(discordReplyBody('', ['att_1', 'att_2'], true)).toBeNull()
    expect(discordReplyBody('', [], true)).toBeNull()
    expect(discordReplyBody('', ['att_1', 'att_1'], false)).toBeNull()
  })

  it('offers a voice message only for sound the server can send as one', () => {
    for (const mimeType of ['audio/mpeg', 'audio/wav', 'audio/ogg', 'audio/mp4', 'audio/webm']) {
      expect(discordVoiceSource(mimeType)).toBe(true)
    }
    expect(discordVoiceSource('audio/midi')).toBe(false)
    expect(discordVoiceSource('application/pdf')).toBe(false)
  })

  it('holds the reply while a file is uploading or has failed', async () => {
    let finish: (response: Response) => void = () => {}
    const fetch = vi.fn((path: string, _init: RequestInit) => path.endsWith('/attachments/limits')
      ? Promise.resolve(json({ ok: true, data: { max_bytes: 1024, max_video_bytes: 2048 } }, 200))
      : new Promise<Response>(resolve => { finish = resolve }))
    vi.stubGlobal('fetch', fetch)
    await mount()
    const input = container.querySelector('textarea')!
    await act(async () => {
      input.value = '파일을 보냅니다.'
      input.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(sendButton().disabled).toBe(false)
    await pick('report.pdf')
    expect(sendButton().disabled).toBe(true)
    await act(async () => { finish(json({ error: 'upload refused' }, 500)) })
    await vi.waitFor(() => expect(container.textContent).toContain('upload refused'))
    expect(sendButton().disabled).toBe(true)
    expect(fetch.mock.calls.every(([path]) => path.includes('/api/v1/attachments'))).toBe(true)
  })

  it('takes ten files and clears them once they are delivered', async () => {
    const { replies } = server(delivered)
    await mount()
    await pick(...Array.from({ length: 11 }, (_, index) => `file-${index}.pdf`))
    await vi.waitFor(() => expect(sendButton().disabled).toBe(false))
    await act(async () => { sendButton().click() })
    await vi.waitFor(() => expect(container.querySelector('a[href$="/500"]')).not.toBeNull())
    expect(replies()[0]?.attachment_ids).toHaveLength(10)
    await act(async () => { button('새 답장').click() })
    await submitText('글만 보냅니다.')
    await vi.waitFor(() => expect(replies()).toHaveLength(2))
    expect(replies()[1]).not.toHaveProperty('attachment_ids')
  })

  it('keeps the files in the identity of an operation', async () => {
    let offline = true
    const { replies } = server((path, body) => {
      if (path.endsWith('/status')) return json({ error: 'receipt missing' }, 404)
      if (offline) throw new Error('offline before admission')
      return delivered(path, body)
    })
    await mount()
    await pick('first.pdf')
    await vi.waitFor(() => expect(sendButton().disabled).toBe(false))
    await act(async () => { sendButton().click() })
    await vi.waitFor(() => expect(container.textContent).toContain('offline before admission'))
    offline = false
    act(() => render(null, { container }))
    await mount()
    await vi.waitFor(() => expect(container.querySelector('textarea')).not.toBeNull())
    await pick('second.pdf')
    await vi.waitFor(() => expect(button('같은 작업으로 다시 보내기').disabled).toBe(false))
    await act(async () => { button('같은 작업으로 다시 보내기').click() })
    await vi.waitFor(() => expect(container.textContent).toContain('처음 입력한 답장과 내용이 다릅니다.'))
    expect(replies()).toHaveLength(1)
  })

  it('lets a refused retry be dropped only after the server says it has no record', async () => {
    let sends = 0
    const { replies } = server((path, body) => {
      if (path.endsWith('/status')) return json({ error: 'receipt missing' }, 404)
      sends += 1
      if (sends === 1) throw new Error('connection lost')
      if (sends === 2) return json({ error: 'attachment is not audio' }, 400)
      return delivered(path, body)
    })
    await mount()
    await pick('first.pdf')
    await vi.waitFor(() => expect(sendButton().disabled).toBe(false))
    await act(async () => { sendButton().click() })
    await vi.waitFor(() => expect(container.textContent).toContain('connection lost'))
    await act(async () => { button('같은 요청 다시 보내기').click() })
    await vi.waitFor(() => expect(container.textContent).toContain('attachment is not audio'))
    expect(container.textContent).not.toContain('버리고 새 답장')
    await act(async () => { button('결과 확인').click() })
    await vi.waitFor(() => expect(container.textContent).toContain('버리고 새 답장'))
    await act(async () => { button('버리고 새 답장').click() })
    expect(container.querySelector('textarea')).not.toBeNull()
    await vi.waitFor(() => expect(sendButton().disabled).toBe(false))
    await act(async () => { sendButton().click() })
    await vi.waitFor(() => expect(container.querySelector('a[href$="/500"]')).not.toBeNull())
    expect(replies()).toHaveLength(3)
    expect(replies()[2]?.operation_id).not.toBe(replies()[0]?.operation_id)
  })

  it('uploads a recording and sends it as a voice message without text', async () => {
    const id = `att_${'a'.repeat(64)}`
    const send = vi.fn(async (path: string, init: RequestInit) => {
      if (path.endsWith('/api/v1/attachments')) {
        return storedUpload(init, { attachment_id: id, mime_type: 'audio/ogg', kind: 'audio' })
      }
      const { operation_id } = JSON.parse(init.body as string)
      return json(receipt(operation_id, { state: 'delivered', message_id: '402' }), 200)
    })
    vi.stubGlobal('fetch', send)
    await mount()
    const picker = container.querySelector<HTMLInputElement>('input[type="file"]')!
    await act(async () => {
      Object.defineProperty(picker, 'files', { value: [new File(['OggS'], 'note.ogg', { type: 'audio/ogg' })], configurable: true })
      picker.dispatchEvent(new Event('change', { bubbles: true }))
    })
    await vi.waitFor(() => expect(container.querySelector('input[type="checkbox"]')).not.toBeNull())
    await act(async () => { container.querySelector<HTMLInputElement>('input[type="checkbox"]')!.click() })
    await act(async () => { button('Discord로 보내기').click() })
    await vi.waitFor(() => expect(container.querySelector('a[href$="/402"]')).not.toBeNull())
    const replies = send.mock.calls.filter(([path]) => path === '/api/v1/keepers/discord/reply')
    expect(replies).toHaveLength(1)
    expect(JSON.parse(replies[0]![1].body as string)).toEqual({
      expected_workspace: workspace,
      operation_id: expect.any(String),
      keeper_name: target.keeperName,
      chat_id: target.chatId,
      content: '',
      attachment_ids: [id],
      as_voice_message: true,
    })
  })

  it('reuses the operation and content after an uncertain submission', async () => {
    const send = vi.fn(async (_path: string, init: RequestInit) => {
      if (send.mock.calls.length === 1) throw new Error('connection lost')
      const { operation_id } = JSON.parse(init.body as string)
      return json(receipt(operation_id, { state: 'outcome_unknown' }), 200)
    })
    vi.stubGlobal('fetch', send)
    await mount()
    await submitText('확인해 주세요.')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('connection lost'))
    expect(send).toHaveBeenCalledTimes(1)
    await act(async () => { button('같은 요청 다시 보내기').click() })
    await vi.waitFor(() => expect(container.textContent).toContain('Discord 전송 여부를 확인할 수 없습니다.'))
    expect(send).toHaveBeenCalledTimes(2)
    expect(send.mock.calls[1]?.[1].body).toEqual(send.mock.calls[0]?.[1].body)
  })

  it('re-enters exact text with the same ID after a reload and an unobserved admission', async () => {
    const send = vi.fn(async (path: string, init: RequestInit) => {
      if (send.mock.calls.length === 1) throw new Error('offline before admission')
      if (path.endsWith('/status')) return json({ error: 'receipt missing' }, 404)
      const { operation_id } = JSON.parse(init.body as string)
      return json(receipt(operation_id, { state: 'delivered', message_id: '401' }), 200)
    })
    vi.stubGlobal('fetch', send)
    await mount()
    await submitText('이 답장을 보냅니다.')
    await vi.waitFor(() => expect(container.textContent).toContain('offline before admission'))
    act(() => render(null, { container }))
    await mount()
    await vi.waitFor(() => expect(container.querySelector('textarea')).not.toBeNull())
    await submitText('다른 답장', '같은 작업으로 다시 보내기')
    await vi.waitFor(() => expect(container.textContent).toContain('처음 입력한 답장과 내용이 다릅니다.'))
    expect(send).toHaveBeenCalledTimes(2)

    await submitText('이 답장을 보냅니다.', '같은 작업으로 다시 보내기')
    await vi.waitFor(() => expect(container.querySelector('a[href$="/401"]')).not.toBeNull())
    expect(send).toHaveBeenCalledTimes(3)
    expect(send.mock.calls[2]?.[1].body).toEqual(send.mock.calls[0]?.[1].body)
  })

  it('derives Discord operator authority from Admin session accountId and shell paths without shell.auth', async () => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    const fetchSpy = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'DashboardShellPathsQuery') {
        return json({
          data: {
            dashboardShell: {
              paths: { effectiveBasePath: '/workspace', effectiveMascRoot: '/workspace/.masc' },
            },
          },
        }, 200)
      }
      return json({}, 404)
    })
    vi.stubGlobal('fetch', fetchSpy)

    // Worker and Player fail closed with 0 fetches
    for (const denied of [makeSignedInSession({ role: 'worker' }), makePlayerSession()]) {
      authSession.value = denied
      expect(await readDiscordOperator()).toBeNull()
    }
    expect(fetchSpy).not.toHaveBeenCalled()

    // Admin reads shell paths via Query.dashboardShell and uses session.accountId as actor
    authSession.value = makeSignedInSession({ accountId: 'acct-admin-discord', role: 'admin' })
    const authority = await readDiscordOperator()
    expect(authority).toEqual({
      actor: 'acct-admin-discord',
      workspace: { base_path: '/workspace', masc_root: '/workspace/.masc' },
    })
    expect(fetchSpy).toHaveBeenCalledTimes(1)
    expect(String(fetchSpy.mock.calls[0]?.[0] ?? '')).toContain('operationName=DashboardShellPathsQuery')

    // GraphQL error or non-absolute path fails closed with null authority
    resourceCache.clearAll()
    vi.stubGlobal('fetch', vi.fn(async () =>
      json({ data: null, errors: [{ message: 'shell unavailable' }] }, 200),
    ))
    expect(await readDiscordOperator()).toBeNull()

    resourceCache.clearAll()
    vi.stubGlobal('fetch', vi.fn(async () =>
      json({
        data: {
          dashboardShell: {
            paths: { effectiveBasePath: 'relative/path', effectiveMascRoot: '/workspace/.masc' },
          },
        },
      }, 200),
    ))
    expect(await readDiscordOperator()).toBeNull()

    resetAuthStateForTests()
    resourceCache.clearAll()
  })

  it('marks the reply textarea aria-invalid and links aria-describedby to the live alert when text exceeds 2000 characters', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => json({}, 404)))
    await mount()
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Discord 답장 내용"]')!
    expect(textarea).not.toBeNull()
    expect(textarea.getAttribute('aria-invalid')).toBeNull()
    expect(textarea.getAttribute('aria-describedby')).toBeNull()

    await act(async () => {
      textarea.value = '가'.repeat(2001)
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(textarea.getAttribute('aria-invalid')).toBe('true')
    const describedBy = textarea.getAttribute('aria-describedby')
    expect(describedBy).toBeTruthy()
    const ids = describedBy!.split(/\s+/).filter(Boolean)
    expect(ids.length).toBeGreaterThan(0)
    const alerts = ids.map((id) => document.getElementById(id))
    expect(alerts.every((el) => el !== null && el.getAttribute('role') === 'alert')).toBe(true)
    expect(alerts.some((el) => el?.textContent?.includes('2,000자까지'))).toBe(true)

    await act(async () => {
      textarea.value = '짧은 답장'
      textarea.dispatchEvent(new Event('input', { bubbles: true }))
    })
    expect(textarea.getAttribute('aria-invalid')).toBeNull()
    expect(textarea.getAttribute('aria-describedby')).toBeNull()
  })

  it('keeps aria-describedby on transport and attachment errors without marking the textarea aria-invalid', async () => {
    vi.stubGlobal('fetch', vi.fn(async (path: string) => {
      if (path.endsWith('/api/v1/attachments')) return json({ code: 'payload_too_large', error: 'upload rejected' }, 413)
      return json({ error: 'rate limited by gateway' }, 429)
    }))
    await mount()
    const textarea = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Discord 답장 내용"]')!

    // Attachment upload error links via aria-describedby without aria-invalid
    await pick('large.pdf')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('upload rejected'))
    const attAlert = container.querySelector<HTMLElement>('[role="alert"]')!
    expect(textarea.getAttribute('aria-invalid')).toBeNull()
    expect(textarea.getAttribute('aria-describedby')?.split(/\s+/)).toContain(attAlert.id)

    // HTTP 429 send failure keeps textarea mounted with aria-describedby alert and no aria-invalid
    act(() => render(null, { container }))
    await mount()
    await submitText('전송 테스트')
    await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('rate limited by gateway'))
    const textarea2 = container.querySelector<HTMLTextAreaElement>('textarea[aria-label="Discord 답장 내용"]')!
    const errAlert = container.querySelector<HTMLElement>('[role="alert"]')!
    expect(textarea2).not.toBeNull()
    expect(textarea2.getAttribute('aria-invalid')).toBeNull()
    expect(textarea2.getAttribute('aria-describedby')?.split(/\s+/)).toContain(errAlert.id)
  })
})
