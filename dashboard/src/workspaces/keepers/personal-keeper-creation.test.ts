// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { authSession } from '../../core/auth'
import { startObserverStream } from '../../core/observer'
import { html } from '../../lib/html'
import { shellToasts } from '../../shell/shell-state'
import { graphqlOperation } from '../../test-support/graphql-request'
import {
  jsonResponse, makeMaSession, resetPersonalKeeperPage, SAMPLE_PROVIDER_ACCOUNTS,
} from '../../test-support/personal-keepers'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeepersWorkspace } from './index'

describe('Creating a personal Keeper', () => {
  beforeEach(() => resetPersonalKeeperPage())

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it.each([404, 409])('warns about a removed model and makes only one conditional assignment after creation (%i)', async (status) => {
    authSession.value = makeMaSession('worker')
    const creations: unknown[] = []
    const assignments: unknown[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [{ keeperId: 'stale-rt-keeper', engineName: 'kp-stale-rt-keeper', runtimeId: 'rt-removed-99', readers: 'OWNER_ONLY' }] } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (method === 'GET' && url.startsWith('/api/v1/auth/keepers/conversation?')) {
        return jsonResponse({
          keeper_id: 'stale-rt-keeper',
          current_conversation_id: null,
          conversations: [],
          conversation_id: null,
          turns: [],
        })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers') {
        creations.push(JSON.parse(String(init?.body)))
        return jsonResponse({ keeper_id: 'fresh-bot', record: 'made', definition: 'written' })
      }
      if (method === 'POST' && url === '/api/v1/auth/keepers/assign') {
        assignments.push(JSON.parse(String(init?.body)))
        return status === 409
          ? jsonResponse({ error: 'Another model is already connected.', code: 'runtime_already_assigned' }, 409)
          : jsonResponse({ error: 'No model of yours has this id.' }, 404)
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const pill = view.getByTestId('ma-keeper-runtime-pill')
      expect(pill.getAttribute('data-tone')).toBe('warn')
      expect(pill.textContent).toContain('재연결 필요')
      const rosterRow = view.container.querySelector('[data-keeper="stale-rt-keeper"]')
      expect(rosterRow).not.toBeNull()
      expect(rosterRow?.textContent).toContain('재연결 필요')
      expect(rosterRow?.querySelector('.kp-status-dot')?.getAttribute('data-tone')).toBe('warn')
      expect(rosterRow?.querySelector('.kp-pill')?.getAttribute('data-tone')).toBe('warn')
    })

    // Create keeper succeeds, optional initial assign fails -> exactly 1 non-contradictory toast
    fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: 'fresh-bot' } })
    fireEvent.input(view.getByLabelText('개별 지시문'), { target: { value: ' \n\t' } })
    const modalRtSelect = view.getByLabelText('처음에 쓸 모델')
    await waitFor(() => expect(modalRtSelect.querySelector('option[value="rt-claude-sonnet"]')).not.toBeNull())
    fireEvent.change(modalRtSelect, { target: { value: 'rt-claude-sonnet' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))

    await waitFor(() => {
      expect(shellToasts.value).toHaveLength(1)
    })
    expect(creations).toEqual([{ keeper_id: 'fresh-bot', activation_mode: 'on_demand' }])
    expect(assignments).toEqual([{ keeper_id: 'fresh-bot', runtime_id: 'rt-claude-sonnet', if_unassigned: true }])
    expect(shellToasts.value[0]?.tone).toBe('info')
    expect(shellToasts.value[0]?.message).toContain(status === 409 ? '다른 모델이 먼저 연결' : '모델을 연결하지 못했습니다')
  })

  it.each([
    { status: 409, record: 'existing', definition: 'existing' },
    { status: 503, record: 'existing', definition: 'written' },
    { status: 200, record: 'made', definition: 'existing' },
  ])('avoids model changes when another request saved the name or settings (first response $status)', async ({ status, record, definition }) => {
    authSession.value = makeMaSession('worker')
    const writes: { url: string; body: unknown }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        writes.push({ url, body: JSON.parse(String(init.body)) })
        if (writes.length === 1 && status !== 200) {
          const error = status === 409 ? 'A different definition exists' : 'Settings could not be saved'
          return jsonResponse({ error }, status)
        }
        return jsonResponse({ keeper_id: 'heron', record, definition })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        const personalKeepers = writes.length === 0 ? [] : [
          { keeperId: 'heron', engineName: 'kp-heron', runtimeId: null, readers: 'OWNER_ONLY' },
        ]
        return jsonResponse({ data: { personalKeepers } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      if (operation === 'IntegrationsReadQuery') return jsonResponse({ data: { personIntegrations: [] } })
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=heron') {
        return jsonResponse({ keeper_id: 'heron', current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request ${url}`)
    }))
    const go = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${go} onInspect=${vi.fn()} />`)
    await view.findByTestId('ma-keepers-empty')
    const open = () => fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    const submit = () => fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    const choice = (name: string) => {
      const radio = view.getByRole('radio', { name })
      if (!(radio instanceof HTMLInputElement)) throw new Error('Expected a radio input')
      return radio
    }
    open()
    expect(choice('부를 때만').checked).toBe(true)
    fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: ' heron ' } })
    const instructions = '  일지를 정리합니다.\n  날짜부터 씁니다.'
    fireEvent.input(view.getByLabelText('개별 지시문'), { target: { value: instructions } })
    const model = view.getByLabelText('처음에 쓸 모델')
    if (!(model instanceof HTMLSelectElement)) throw new Error('Expected a model list')
    await waitFor(() => expect(Array.from(model.options, option => option.value)).toContain('rt-claude-sonnet'))
    fireEvent.change(model, { target: { value: 'rt-claude-sonnet' } })
    fireEvent.click(choice('스스로 시작'))
    const request = {
      url: '/api/v1/auth/keepers', body: { keeper_id: 'heron', activation_mode: 'autonomous', instructions },
    }
    submit()
    if (status === 200) {
      await waitFor(() => expect(go).toHaveBeenCalledWith('/keepers/heron/chat?scope=personal'))
      expect(writes).toEqual([request])
      return
    }
    await view.findByTestId('ma-create-keeper-error')
    expect(go).not.toHaveBeenCalled()
    expect(choice('스스로 시작').checked).toBe(true)
    expect(writes).toEqual([request])
    if (status === 503) {
      await waitFor(() => expect(view.container.querySelector('[data-keeper="heron"]')).not.toBeNull())
      expect(model.disabled).toBe(true)
      expect(model.value).toBe('')
    } else {
      expect(model.value).toBe('rt-claude-sonnet')
      fireEvent.click(choice('부를 때만'))
    }
    submit()
    await waitFor(() => expect(go).toHaveBeenCalledWith('/keepers/heron/chat?scope=personal'))
    expect(go).toHaveBeenCalledTimes(1)
    expect(writes.slice(1)).toEqual([status === 503 ? request : {
      ...request, body: { ...request.body, activation_mode: 'on_demand' },
    }])
  })

  it.each(['before', 'during'])('does not assign a model withdrawn %s creation', async (when) => {
    authSession.value = makeMaSession('worker')
    let providerReads = 0
    let withdrawn = false
    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start(controller) { events = controller } })
    let finish!: () => void
    const pending = new Promise<void>(resolve => { finish = resolve })
    const writes: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(stream, { headers: observerHeaders })
      if (init?.method === 'POST') {
        writes.push(url)
        await pending
        return jsonResponse({ keeper_id: 'tern', record: 'made', definition: 'written' })
      }
      const operation = graphqlOperation(url, init)
      if (operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [
          { keeperId: 'heron', engineName: 'kp-heron', runtimeId: null, readers: 'OWNER_ONLY' },
        ] } })
      }
      if (operation === 'PersonalKeepersWireProviderAccountsQuery') {
        providerReads += 1
        if (withdrawn && when === 'before') return jsonResponse({ error: 'Account list unavailable' }, 503)
        const options = withdrawn ? { ...SAMPLE_PROVIDER_ACCOUNTS, runtimes: [] } : SAMPLE_PROVIDER_ACCOUNTS
        return jsonResponse({ data: { providerAccounts: options } })
      }
      if (operation === 'IntegrationsReadQuery') return jsonResponse({ data: { personIntegrations: [] } })
      if (url === '/api/v1/auth/keepers/conversation?keeper_id=heron') {
        return jsonResponse({ keeper_id: 'heron', current_conversation_id: null, conversations: [], conversation_id: null, turns: [] })
      }
      throw new Error(`Unexpected request ${url}`)
    }))
    const watching = startObserverStream({ autoReconnect: false })
    const go = vi.fn()
    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${go} onInspect=${vi.fn()} />`)
    try {
      await waitFor(() => expect(providerReads).toBeGreaterThanOrEqual(2))
      const header = await view.findByTestId('ma-header-runtime-select')
      const connect = view.getByTestId('ma-header-assign-btn')
      if (!(connect instanceof HTMLButtonElement)) throw new Error('Expected the assignment button')
      const select = (control: HTMLElement) => fireEvent.change(control, { target: { value: 'rt-claude-sonnet' } })
      await waitFor(() => expect(header.querySelector('option[value="rt-claude-sonnet"]')).not.toBeNull())
      select(header)
      expect(connect.disabled).toBe(false)
      fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
      fireEvent.input(view.getByLabelText('개인 Keeper 이름'), { target: { value: 'tern' } })
      const model = view.getByLabelText('처음에 쓸 모델')
      if (!(model instanceof HTMLSelectElement)) throw new Error('Expected a model list')
      select(model)
      expect(model.value).toBe('rt-claude-sonnet')
      const submit = () => fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
      if (when === 'during') {
        submit()
        await waitFor(() => expect(writes).toEqual(['/api/v1/auth/keepers']))
      }
      withdrawn = true
      act(() => {
        events.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
          type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'provider_accounts', scope: 'workspace',
        })}\n\n`))
      })
      await waitFor(() => expect(model.value).toBe(''), { timeout: 2000 })
      expect(connect.disabled).toBe(true)
      if (when === 'before') submit()
      finish()
      await waitFor(() => expect(go).toHaveBeenCalledWith('/keepers/tern/chat?scope=personal'))
      expect(writes).toEqual(['/api/v1/auth/keepers'])
      expect(shellToasts.value.at(-1)?.tone).toBe(when === 'during' ? 'info' : 'success')
    } finally {
      finish()
      events.close()
      await watching
    }
  })

  it('names a wrong character at the field and leaves a taken name to the server', async () => {
    authSession.value = makeMaSession('worker')
    const postCalls: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'POST') {
        postCalls.push(url)
        return jsonResponse({ error: 'keeper_name "docker" is taken' }, 400)
      }
      const operation = graphqlOperation(url, init)
      if (method === 'GET' && operation === 'PersonalKeepersWireListQuery') {
        return jsonResponse({ data: { personalKeepers: [] } })
      }
      if (method === 'GET' && operation === 'PersonalKeepersWireProviderAccountsQuery') {
        return jsonResponse({ data: { providerAccounts: SAMPLE_PROVIDER_ACCOUNTS } })
      }
      throw new Error(`Unexpected request: ${method} ${url}`)
    }))

    const view = render(html`<${RoutedScreen} screen=${KeepersWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.getByTestId('ma-keepers-empty')).toBeTruthy()
    })

    fireEvent.click(view.getByTestId('ma-create-keeper-btn'))
    const nameInput = view.getByLabelText('개인 Keeper 이름')

    // Uppercase name blocked client-side with explicit uppercase error
    fireEvent.input(nameInput, { target: { value: 'MyKeeper' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    await waitFor(() => {
      expect(view.getByTestId('ma-create-keeper-error').textContent).toContain('대문자')
    })

    expect(document.activeElement).toBe(nameInput)
    expect(nameInput.getAttribute('aria-invalid')).toBe('true')
    expect(nameInput.getAttribute('aria-describedby')?.split(' ')).toContain(view.getByTestId('ma-create-keeper-error').id)

    expect(postCalls).toEqual([])

    // The server alone knows which names are taken; its reason is shown.
    fireEvent.input(nameInput, { target: { value: 'docker' } })
    fireEvent.click(view.getByTestId('ma-create-keeper-submit'))
    await waitFor(() => {
      expect(view.getByTestId('ma-create-keeper-error').textContent).toContain('is taken')
    })
    expect(postCalls).toHaveLength(1)
  })
})
