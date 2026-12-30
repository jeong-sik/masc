// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
  parseKeepersGqlVariables,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import { authSession } from '../../core/auth'
import { observerConnected, startObserverStream } from '../../core/observer'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlCandleLedgerReady, isKeeperCandleLedgerRead } from '../../test-support/candle-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { loadKeeperRoster } from './keeper-roster-read'
import { transcribeVoiceAudio } from '../../api/voice-transcribe'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import { KeepersWorkspace } from './index'
import { finishObserver, makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the draft in the composer', () => {
  setUpKeeperScreens()

  it.each([
    'unchanged', 'transient failure', 'partial list', 'membership changed',
    'refused', 'restarted server', 'different owner', 'different selection', 'different account',
  ])('keeps a draft only for the same chat across a paged refresh (%s)', async change => {
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'member' })
    const keeper = makeRosterKeeper()
    const extra = makeRosterKeeper({ name: 'z-studio' })
    let grown = false
    const file = new File(['%PDF-1.4'], 'note.pdf', { type: 'application/pdf' })
    const id = 'att_' + 'a'.repeat(64)
    let release!: () => void
    const lastPage = new Promise<void>(resolve => { release = resolve })
    let retry = false
    const partial = change === 'partial list'
    const interrupted = partial || change === 'transient failure' || change === 'membership changed'
    let waiting = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const rawUrl = String(input)
      const { pathname } = new URL(rawUrl, 'http://localhost')
      if (pathname === '/api/v1/attachments') return Response.json({
        attachment_id: id, url: '/api/v1/attachments/' + id,
        filename: file.name, mime_type: file.type, kind: 'document', bytes: file.size,
      })
      // Every server process is an observer of its own.
      const common = { observer_instance_id: grown && change === 'restarted server' ? 'other' : 'draft' }
      if (isKeepersRosterGqlUrl(rawUrl, init)) {
        const vars = parseKeepersGqlVariables(rawUrl, init)
        if (!grown && !partial) return Response.json(makeKeepersRosterGqlEnvelope({ ...common, limit: 1, total: 1, truncated: false, keepers: [keeper] }))
        const owner = change === 'different owner'
          ? { ...keeper, ownership: { kind: 'person', owner_account_id: 'member' } } : keeper
        const scope = { ...common, limit: 1, total: 2, roster_revision: 'two' }
        if (vars.offset === undefined || vars.offset === null) return Response.json(makeKeepersRosterGqlEnvelope({
          ...scope, offset: 0, next_offset: 1, truncated: true, keepers: [owner],
        }))
        const last = { ...scope, offset: 1, truncated: false, keepers: [extra] }
        if (!grown) return Response.json(makeKeepersRosterGqlEnvelope({ ...last, keepers: [] }))
        waiting = true
        await lastPage
        if (!retry && change === 'membership changed') return Response.json(makeKeepersRosterGqlEnvelope({ ...last, roster_revision: 'new' }))
        if (!retry && (interrupted || change === 'refused')) {
          return Response.json({ error: 'not available' }, { status: interrupted ? 503 : 403 })
        }
        return Response.json(makeKeepersRosterGqlEnvelope(last))
      }
      if (isKeepersTurnsGqlUrl(rawUrl, init)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({ ...common, keepers: [] }))
      }
      return Response.json({ ...common, operations: [], messages: [], rows: [], keepers: [] })
    }))
    const panel = (name: string) =>
      html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`
    const view = render(panel(keeper.name))
    const composer = () => view.container.querySelector<HTMLTextAreaElement>('.kp-textarea')
    await waitFor(() => expect(composer()).not.toBeNull())
    fireEvent.input(composer()!, { target: { value: 'unsent draft' } })
    fireEvent.drop(view.getByTestId('attachment-composer'), { dataTransfer: { files: [file], types: ['Files'] } })
    await waitFor(() => expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))
    grown = true
    let loading!: Promise<void>
    await act(async () => { loading = loadKeeperRoster('sse') })
    try {
      await waitFor(() => expect(waiting).toBe(true))
      if (!partial) expect(composer()).toBeNull()
      if (change === 'different selection') view.rerender(panel(extra.name))
      if (change === 'different account') {
        act(() => { authSession.value = makeSignedInSession({ role: 'admin', accountId: 'other' }) })
      }
    } finally {
      await act(async () => {
        release()
        await loading
      })
    }
    if (interrupted || change === 'refused') {
      expect(composer()).toBeNull()
      retry = true
      await act(async () => { await loadKeeperRoster('manual') })
    }
    await waitFor(() => expect(composer()).not.toBeNull())
    const kept = !['different owner', 'different selection', 'different account'].includes(change)
    expect(composer()?.value).toBe(kept ? 'unsent draft' : '')
    expect(view.queryByTestId('attachment-chip')?.getAttribute('data-status'))
      .toBe(kept ? 'ready' : undefined)
  })

  it.each(['first', 'continuation', 'first GraphQL', 'continuation GraphQL'])('retains the mounted Keeper chat and draft on a retryable %s page failure', async page => {
    const keeper = makeRosterKeeper()
    let status = 200
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url, init)) {
        const vars = parseKeepersGqlVariables(url, init)
        if (page.startsWith('continuation')) {
          const scope = { observer_instance_id: 'draft', roster_revision: 'same', total: 2, limit: 1 }
          if (vars.offset !== 1) return Response.json(makeKeepersRosterGqlEnvelope({
            ...scope, offset: 0, next_offset: 1, truncated: true, keepers: [keeper],
          }))
          if (status === 200) return Response.json(makeKeepersRosterGqlEnvelope({
            ...scope, offset: 1, truncated: false, keepers: [makeRosterKeeper({ name: 'studio' })],
          }))
        }
        if (status === 503 && page.endsWith('GraphQL')) {
          return Response.json({
            data: null,
            errors: [{ message: 'directory unavailable', path: ['keepers'], extensions: { code: 'KEEPER_ROSTER_UNAVAILABLE' } }],
          })
        }
        return status === 200 ? Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper] }))
          : Response.json({ error: 'roster unavailable' }, { status })
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        return Response.json(makeKeepersTurnsGqlEnvelope({
          ...(page.startsWith('continuation') ? { observer_instance_id: 'draft' } : {}),
          keepers: [],
        }))
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" entityId=${keeper.name} entityTab="chat" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const composer = () => view.container.querySelector<HTMLTextAreaElement>('.kp-textarea')
    await waitFor(() => expect(composer()).not.toBeNull())
    const first = composer()!
    fireEvent.input(first, { target: { value: 'unsent draft' } })

    status = 503
    await act(async () => { await loadKeeperRoster('sse') })
    expect(view.getByText(/마지막 목록 · 갱신 실패/)).toBeTruthy()
    expect(composer()).toBe(first)
    expect(first.value).toBe('unsent draft')

    status = 200
    await act(async () => { await loadKeeperRoster('sse') })
    expect(view.queryByText(/마지막 목록 · 갱신 실패/)).toBeNull()
    expect(composer()).toBe(first)
    expect(first.value).toBe('unsent draft')

    status = 404
    await act(async () => { await loadKeeperRoster('sse') })
    expect(composer()).toBeNull()
  })

  it('adds wardrobe requests to the same Keeper chat draft with its attachment and leaves sending to the user', async () => {
    const keeper = makeRosterKeeper()
    const other = makeRosterKeeper({ name: 'another-keeper' })
    const privateKeeper = { ...keeper, name: 'private-keeper', ownership: { kind: 'person', owner_account_id: 'someone-else' } }
    const attachmentId = `att_${'a'.repeat(64)}`
    const file = new File(['%PDF-1.4'], 'sketch.pdf', { type: 'application/pdf' })
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const { pathname } = new URL(String(input), 'http://localhost')
      if ((init?.method ?? 'GET') !== 'GET') writes.push(pathname)
      if (pathname === '/api/v1/attachments') return Response.json({
        attachment_id: attachmentId, url: `/api/v1/attachments/${attachmentId}`,
        filename: file.name, mime_type: file.type, kind: 'document', bytes: file.size,
      })
      if (isKeepersRosterGqlUrl(String(input), init)) return Response.json(makeKeepersRosterGqlEnvelope({ keepers: [keeper, other, privateKeeper] }))
      if (isKeepersTurnsGqlUrl(String(input), init)) return Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      if (pathname.endsWith('/items')) return Response.json({
        status: 'ready', keeper: pathname.split('/').at(-2), equipment: keeper.portrait_equipment,
        balance_milli: '0', owned_items: ['scarf'], catalog: [
          { id: 'glasses', slot: 'face', price_status: 'priced', price_milli: '0' },
          { id: 'scarf', slot: 'neck', price_status: 'unpriced' },
        ],
      })
      if (isKeeperCandleLedgerRead(input, init)) return Response.json({ data: gqlCandleLedgerReady({ ledgerState: 'MISSING' }) })
      if (pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
      return Response.json({ keepers: [], rows: [], messages: [], has_more: false })
    }))
    function RoutedKeepers() {
      const route = currentRoute.value
      return html`<${RoutedScreen} screen=${KeepersWorkspace} subroute=${route.subroute} entityId=${route.entityId} entityTab=${route.entityTab}
        onNavigate=${resetRouterForTests} onInspect=${vi.fn()} />`
    }
    resetRouterForTests(`/keepers/${keeper.name}/chat`)
    const view = render(html`<${RoutedKeepers} />`)
    const composer = async () => await view.findByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    const openWardrobe = () => fireEvent.click(view.getByText('초상화 · Candle', { selector: 'button' }))
    const stageItem = async (name: string) => {
      openWardrobe()
      fireEvent.click(await view.findByLabelText(`${name} 미리보기`))
      fireEvent.click(await view.findByText('대화 초안에 담기', { selector: 'button' }))
      expect(currentRoute.peek().path).toBe(`/keepers/${keeper.name}/chat`)
      return composer()
    }
    try {
      const original = '/btw 먼저 이 스케치를 봐 줘.  '
      fireEvent.input(await composer(), { target: { value: original } })
      fireEvent.drop(view.getByTestId('attachment-composer'), { dataTransfer: { files: [file], types: ['Files'] } })
      await waitFor(() => expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))

      const purchase = 'glasses 장신구를 최대 0 milli-Candle에 구매하고 착용해 줘.'
      const equip = 'scarf 장신구를 neck 부위에 착용해 줘.'
      const first = await stageItem('안경')
      expect(first.value).toBe(`${purchase}\n\n${original}`)
      expect(first.readOnly).toBe(false)
      expect(document.activeElement).toBe(first)
      expect((await stageItem('안경')).value).toBe(`${purchase}\n\n${original}`)
      expect((await stageItem('목도리')).value).toBe(`${equip}\n\n${purchase}\n\n${original}`)
      expect(view.getByTestId('attachment-chip').textContent).toContain(file.name)
      expect(view.getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready')

      act(() => resetRouterForTests(`/keepers/${other.name}/chat`))
      expect((await composer()).value).toBe('')
      expect(view.queryByTestId('attachment-chip')).toBeNull()
      fireEvent.input(await composer(), { target: { value: '이 계정의 초안' } })
      act(() => { authSession.value = makeSignedInSession({ accountId: 'other-account', role: 'worker' }) })
      expect((await composer()).value).toBe('')
      act(() => resetRouterForTests(`/keepers/${privateKeeper.name}/portrait-candle`))
      fireEvent.click(await view.findByLabelText('안경 미리보기'))
      expect(view.queryByText('대화 초안에 담기', { selector: 'button' })).toBeNull()
      expect(writes).toEqual(['/api/v1/attachments'])
    } finally {
      view.unmount()
      resetRouterForTests()
    }
  })

  it('keeps newer composer edits when a Steer control read finishes', async () => {
    const keeper = makeRosterKeeper({ chat_control_token: null })
    let resolveTurns!: (response: Response) => void
    const turns = new Promise<Response>(resolve => { resolveTurns = resolve })
    const sent: unknown[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = new URL(String(input), 'http://localhost').pathname
      if (isKeepersTurnsGqlUrl(String(input), init)) return turns
      if (path === '/api/v1/keepers/chat/stream') {
        sent.push(JSON.parse(String(init?.body)).message)
        return Response.json({ error: 'fixture' }, { status: 409 })
      }
      return Response.json({ messages: [], operations: [] })
    }))
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const input = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    fireEvent.input(input, { target: { value: 'first request' } })
    fireEvent.keyDown(input, { key: 'Enter', metaKey: true })
    fireEvent.input(input, { target: { value: 'next unsent request' } })
    await act(async () => resolveTurns(Response.json(makeKeepersTurnsGqlEnvelope({ keepers: [{ keeper_name: keeper.name, status: 'ok', turn: null }] }))))
    await waitFor(() => expect(sent).toEqual(['first request']))
    expect(input.value).toBe('next unsent request')
  })

  it('sends the recorded voice as raw audio', async () => {
    const sent: RequestInit[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(String(input)).toBe('/api/v1/voice/transcribe')
      sent.push(init ?? {})
      return Response.json({ text: 'hello world' })
    })
    expect(await transcribeVoiceAudio(new Uint8Array([1, 2, 3, 4]).buffer, 'audio/webm'))
      .toEqual({ ok: true, value: 'hello world' })
    expect(sent).toHaveLength(1)
    expect(new Headers(sent[0]!.headers).get('Content-Type')).toBe('audio/webm')
    expect(sent[0]!.body instanceof ArrayBuffer || sent[0]!.body instanceof Uint8Array).toBe(true)
  })

  it('empties the box once a turn of this Keeper has read the words, even one that never succeeds', async () => {
    const keeper = 'code-reviewer-sister'
    let observer!: ReadableStreamDefaultController<Uint8Array>
    let note = { keeper, pending: true, note: { text: 'Resume task 195', created_by: 'admin', created_at: 10, consumed_at: null as number | null, consumed_turn: null as number | null } }
    let noteReads = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: controller => { observer = controller } }),
          { headers: observerHeaders })
      }
      if (url.endsWith('/operator-note')) {
        noteReads += 1
        return Response.json(note)
      }
      return Response.json({ entries: [], tools: [], rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    // The server sends this when a turn takes its place and when it lets go, whether or not it succeeded.
    const turnMoves = (name: string) => act(async () => {
      observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({ type: 'keeper_turn_changed', name })}\n\n`))
    })
    try {
      const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      const box = view.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
      await waitFor(() => expect(box.value).toBe('Resume task 195'))
      expect(view.queryByTestId('keeper-words-delivered')).toBeNull()

      const before = noteReads
      await turnMoves(keeper)
      await waitFor(() => expect(noteReads).toBe(before + 1))
      expect(box.value).toBe('Resume task 195')

      note = { ...note, pending: false, note: { ...note.note, consumed_at: 13, consumed_turn: 12 } }
      await turnMoves('another-keeper')
      await turnMoves(keeper)
      await waitFor(() => expect(box.value).toBe(''))
      expect(noteReads).toBe(before + 2)
      const said = view.getByTestId('keeper-words-delivered').textContent
      expect(said).toContain('Resume task 195')
      expect(said).toContain('12')
    } finally {
      await finishObserver(observer, stream)
    }
  })
})
