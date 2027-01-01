import '@testing-library/jest-dom/vitest'
import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import {
  makePlayerSession,
  makeSignedInSession,
  makeSignedOutSession,
} from '../../test-support/auth-session'
import { broadcastPreview, broadcastSaved, broadcastDenied } from '../../test-support/operator-broadcast'
import { OperatorBroadcast } from './operator-broadcast'

const admin = makeSignedInSession({
  accountId: 'admin-id',
  email: null,
  displayName: 'Workspace Admin',
  role: 'admin',
  csrfToken: 'test-csrf',
  authMethods: { google: false, github: true },
  workspaceId: 'workspace-1',
})

function openBroadcast(message: string) {
  fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
  fireEvent.input(screen.getByRole('textbox', { name: '메시지' }), { target: { value: message } })
}

function previewResponse(message: string) {
  return Response.json(broadcastPreview(message))
}

describe('Operator broadcast in Fleet Pulse', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = admin
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('hides workspace broadcast for non-admin workers, players, and signed-out sessions', () => {
    authSession.value = { ...admin, role: 'worker' }
    render(html`<${OperatorBroadcast} />`)
    expect(screen.queryByRole('button', { name: 'Keeper 방송' })).toBeNull()
    act(() => { authSession.value = makePlayerSession() })
    expect(screen.queryByRole('button', { name: 'Keeper 방송' })).toBeNull()
    act(() => { authSession.value = makeSignedOutSession() })
    expect(screen.queryByRole('button', { name: 'Keeper 방송' })).toBeNull()
  })

  it('sends the previewed text only after explicit confirmation with cookie CSRF', async () => {
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse('Fleet update'))
      .mockResolvedValueOnce(Response.json(broadcastSaved('Fleet update')))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast('  Fleet update  ')
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    const confirm = await screen.findByRole('button', { name: '방송 보내기' })
    expect(fetch).toHaveBeenCalledTimes(1)
    expect(fetch.mock.calls[0]?.[0]).toBe('/api/v1/operator/action')
    expect(JSON.parse(String(fetch.mock.calls[0]?.[1]?.body))).toEqual({
      action_type: 'broadcast',
      target_type: 'workspace',
      payload: { message: 'Fleet update' },
    })
    expect(screen.getByText('Fleet update')).toBeInTheDocument()
    fireEvent.click(confirm, { detail: 2 })
    expect(fetch).toHaveBeenCalledTimes(1)
    fireEvent.click(confirm, { detail: 1 })
    expect(await screen.findByText('방송이 저장됐습니다. 기록 #42 · 개별 멘션은 없습니다.')).toBeInTheDocument()
    expect(fetch).toHaveBeenCalledTimes(2)
    expect(fetch.mock.calls[1]?.[0]).toBe('/api/v1/operator/confirm')
    expect(JSON.parse(String(fetch.mock.calls[1]?.[1]?.body))).toEqual({
      confirm_token: 'opc_test', decision: 'confirm',
    })
    for (const [, init] of fetch.mock.calls) {
      const headers = new Headers(init?.headers)
      expect(headers.get('x-masc-csrf-token')).toBe('test-csrf')
      expect(headers.get('authorization')).toBeNull()
      expect(init?.credentials).toBe('same-origin')
    }
  })

  it('keeps focus inside through pending requests and the receipt without repeating a send', async () => {
    let resolvePreview!: (response: Response) => void
    let resolveConfirm!: (response: Response) => void
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockImplementationOnce(() => new Promise(resolve => { resolvePreview = resolve }))
      .mockImplementationOnce(() => new Promise(resolve => { resolveConfirm = resolve }))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    const opener = screen.getByRole('button', { name: 'Keeper 방송' })
    openBroadcast('Fleet update')
    const dialog = screen.getByRole('dialog')
    const preview = screen.getByRole('button', { name: '미리보기' })
    preview.focus()
    expect(fireEvent.keyDown(preview, { key: 'Enter', repeat: true })).toBe(false)
    fireEvent.click(preview)
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1))
    expect(screen.getByRole('status')).toHaveFocus()
    fireEvent.keyDown(document.activeElement!, { key: 'Tab' })
    expect(dialog.contains(document.activeElement)).toBe(true)
    await act(async () => { resolvePreview(previewResponse('Fleet update')) })
    expect(screen.getByText('Fleet update')).toHaveFocus()
    const send = screen.getByRole('button', { name: '방송 보내기' })
    send.focus()
    expect(fireEvent.keyDown(send, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(send, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
    fireEvent.click(send)
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
    expect(screen.getByRole('status')).toHaveFocus()
    fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
    fireEvent.click(send)
    await act(async () => { resolveConfirm(Response.json(broadcastSaved('Fleet update'))) })
    expect(screen.getByRole('status')).toHaveFocus()
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '닫기' }))
    expect(opener).toHaveFocus()
    expect(fireEvent.keyDown(opener, { key: 'Enter', repeat: true })).toBe(false)
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('keeps the draft when the server preview differs', async () => {
    const fetch = vi.fn<typeof globalThis.fetch>().mockResolvedValueOnce(previewResponse('different text'))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast('my draft')
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    expect(await screen.findByRole('alert')).toHaveTextContent('미리보기를 불러오지 못했습니다')
    expect(screen.getByRole('alert')).toHaveFocus()
    expect(screen.getByRole('textbox', { name: '메시지' })).toHaveValue('my draft')
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it('cancels a staged broadcast without sending it', async () => {
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse('cancel this'))
      .mockResolvedValueOnce(Response.json(broadcastDenied('cancel this')))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast('cancel this')
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    await screen.findByRole('button', { name: '방송 보내기' })
    fireEvent.click(screen.getByRole('button', { name: '취소' }))
    // Removing the dialog and restoring focus in the overlay cleanup are
    // separate steps of the asynchronous deny response.
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).toBeNull()
      expect(screen.getByRole('button', { name: 'Keeper 방송' })).toHaveFocus()
    })
    expect(fetch).toHaveBeenCalledTimes(2)
    expect(JSON.parse(String(fetch.mock.calls[1]?.[1]?.body))).toEqual({
      confirm_token: 'opc_test', decision: 'deny',
    })
  })

  it('does not close a preview in response to a cancellation of another message', async () => {
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse('draft retained'))
      .mockResolvedValueOnce(Response.json(broadcastDenied('another draft')))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast('draft retained')
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    await screen.findByRole('button', { name: '방송 보내기' })
    fireEvent.click(screen.getByRole('button', { name: '취소' }))
    expect(await screen.findByRole('alert')).toHaveTextContent('미리보기 취소 결과를 확인하지 못했습니다')
    expect(screen.getByText('draft retained')).toBeInTheDocument()
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('can dismiss an expired preview after the server refuses the deny', async () => {
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse('draft retained'))
      .mockResolvedValueOnce(Response.json({ status: 'error', error: 'pending confirmation expired' }, { status: 400 }))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast('draft retained')
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    await screen.findByRole('button', { name: '방송 보내기' })
    fireEvent.click(screen.getByRole('button', { name: '취소' }))
    expect(await screen.findByRole('alert')).toHaveTextContent('미리보기 취소 결과를 확인하지 못했습니다')
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '닫기' }))
    expect(screen.queryByRole('dialog')).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
    expect(screen.getByRole('textbox', { name: '메시지' })).toHaveValue('draft retained')
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('reports a committed broadcast whose mention was rejected without offering a resend', async () => {
    const message = 'Check @misspelled-keeper'
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse(message))
      .mockResolvedValueOnce(Response.json(broadcastSaved(message, 'rejected', 'misspelled-keeper', 'target_not_configured')))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast(message)
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    fireEvent.click(await screen.findByRole('button', { name: '방송 보내기' }))

    const alert = await screen.findByRole('alert')
    expect(alert).toHaveTextContent('방송이 저장됐습니다')
    expect(alert).toHaveTextContent('@misspelled-keeper 멘션 전달이 거절됐습니다')
    expect(alert).toHaveTextContent('해당 이름의 Keeper가 설정되어 있지 않습니다')
    expect(screen.getByText(message)).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '닫기' }))
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
    expect(screen.getByRole('textbox', { name: '메시지' })).toHaveValue('')
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it.each(['trace', 'token', 'actor', 'message', 'result', 'wrong decision', 'accepted only', 'bare success'])(
    'keeps a consumed preview unconfirmed on %s mismatch', async problem => {
      const message = 'status'
      const saved = broadcastSaved(message)
      const receipt = problem === 'trace' ? { ...saved, trace_id: 'other' }
        : problem === 'token' ? { ...saved, executed_action: { ...saved.executed_action, confirm_token: 'other' } }
        : problem === 'actor' ? { ...saved, executed_action: { ...saved.executed_action, actor: 'other' } }
        : problem === 'message' ? broadcastSaved('other')
        : problem === 'result' ? { ...saved, result: broadcastSaved('other').result }
        : problem === 'wrong decision' ? broadcastDenied(message)
        : problem === 'bare success' ? { status: 'ok', decision: 'confirm' }
        : saved
      const fetch = vi.fn<typeof globalThis.fetch>()
        .mockResolvedValueOnce(previewResponse(message))
        .mockResolvedValueOnce(Response.json(receipt, { status: problem === 'accepted only' ? 202 : 200 }))
      vi.stubGlobal('fetch', fetch)
      render(html`<${OperatorBroadcast} />`)
      openBroadcast(message)
      fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
      fireEvent.click(await screen.findByRole('button', { name: '방송 보내기' }))
      expect(await screen.findByRole('alert')).toHaveTextContent('전송 결과를 확인하지 못했습니다')
      expect(screen.getByText(message)).toBeInTheDocument()
      expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
      fireEvent.click(screen.getByRole('button', { name: '닫기' }))
      fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
      expect(screen.getByRole('alert')).toHaveTextContent('중복 방송')
      expect(screen.getByText(message)).toBeInTheDocument()
      expect(screen.queryByRole('textbox')).toBeNull()
      expect(screen.queryByRole('button', { name: '미리보기' })).toBeNull()
      fireEvent.click(screen.getByRole('button', { name: '기록 확인 후 새 방송 작성' }))
      expect(screen.getByRole('textbox')).toHaveValue('')
      expect(screen.getByRole('button', { name: '미리보기' })).toBeDisabled()
      expect(fetch).toHaveBeenCalledTimes(2)
    },
  )

  it('keeps a pending mention distinct from the saved message', async () => {
    const message = 'check @alpha'
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse(message))
      .mockResolvedValueOnce(Response.json(broadcastSaved(message, 'pending', 'alpha')))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast(message)
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    fireEvent.click(await screen.findByRole('button', { name: '방송 보내기' }))
    expect(await screen.findByText(/기록 #42 · 멘션 전달은 대기 중입니다/)).toBeInTheDocument()
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('keeps the preview visible after a lost confirmation receipt without resending', async () => {
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockResolvedValueOnce(previewResponse('check delivery'))
      .mockRejectedValueOnce(new TypeError('connection lost'))
    vi.stubGlobal('fetch', fetch)
    const pulse = render(html`<${OperatorBroadcast} />`)
    openBroadcast('check delivery')
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    fireEvent.click(await screen.findByRole('button', { name: '방송 보내기' }))
    expect(await screen.findByRole('alert')).toHaveTextContent('전송 결과를 확인하지 못했습니다')
    expect(screen.getByRole('alert')).toHaveFocus()
    expect(screen.getByText('check delivery')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    fireEvent.keyDown(document.activeElement!, { key: 'Escape' })
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
    expect(screen.getByRole('alert')).toHaveFocus()
    expect(screen.getByText('check delivery')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: '미리보기' })).toBeNull()
    pulse.unmount()

    act(() => {
      authSession.value = { ...admin, workspaceId: 'workspace-2' }
      sessionEpoch.value += 1
    })
    render(html`<${OperatorBroadcast} />`)
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
    expect(screen.getByRole('textbox')).toHaveValue('')
    act(() => {
      authSession.value = admin
      sessionEpoch.value += 1
    })
    fireEvent.click(screen.getByRole('button', { name: 'Keeper 방송' }))
    expect(screen.getByRole('alert')).toHaveTextContent('전송 결과를 확인하지 못했습니다')
    expect(screen.queryByText('check delivery')).toBeNull()
    expect(screen.queryByRole('textbox')).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: '기록 확인 후 새 방송 작성' }))
    expect(screen.getByRole('textbox')).toHaveValue('')
    expect(screen.getByRole('textbox')).toHaveFocus()
    expect(fetch).toHaveBeenCalledTimes(2)
  })

  it('drops a pending preview when the active account changes', async () => {
    let resolvePreview!: (response: Response) => void
    const fetch = vi.fn<typeof globalThis.fetch>()
      .mockImplementationOnce(() => new Promise(resolve => { resolvePreview = resolve }))
    vi.stubGlobal('fetch', fetch)
    render(html`<${OperatorBroadcast} />`)
    openBroadcast('old account')
    fireEvent.click(screen.getByRole('button', { name: '미리보기' }))
    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(1))
    act(() => {
      authSession.value = { ...admin, accountId: 'another-admin', csrfToken: 'another-token' }
      sessionEpoch.value += 1
    })
    await act(async () => { resolvePreview(previewResponse('old account')) })
    expect(screen.queryByRole('dialog')).toBeNull()
    expect(screen.queryByRole('button', { name: '방송 보내기' })).toBeNull()
    expect(fetch).toHaveBeenCalledTimes(1)
  })
})
