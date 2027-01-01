// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { sayYes } from '../../test-support/confirm'
import { routed } from '../../test-support/routed-screen'
import { answer, answering, RECORDED_SINCE_MS, wirePat, writes } from './credentials.test-fixture'
import { AccountWorkspace } from './index'

const LIST = 'GET /api/v1/auth/pats'
const ISSUE = 'POST /api/v1/auth/pats'

describe('Account → 액세스 토큰 (PatsTab)', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'worker' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  const rows = () => [...container.querySelectorAll('[data-pat-id]')].map((row) => row.getAttribute('data-pat-id'))
  const rowButton = (id: string) =>
    [...container.querySelectorAll<HTMLButtonElement>(`[data-pat-id="${id}"] button`)].find((button) => button.textContent?.trim() === '해지')

  /** The server holds `left`, and each answer to a list shows what it holds then. */
  async function openWith(
    left: { now: readonly unknown[] },
    answers: Readonly<Record<string, () => Response | Promise<Response>>> = {},
  ) {
    const sent = answering({
      [LIST]: () => answer({ recorded_since_ms: RECORDED_SINCE_MS, pats: left.now }),
      ...answers,
    })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'pats', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(rows()).toHaveLength(left.now.length))
    return sent
  }

  it('makes no token without a name, and sends the name first and trimmed', async () => {
    const sent = await openWith({ now: [] }, { [ISSUE]: () => answer({ pat_id: 'p-new', token: 'token-once' }) })
    const form = container.querySelector('form')!
    const name = form.querySelector<HTMLInputElement>('input[type="text"]')!
    const submit = form.querySelector<HTMLButtonElement>('button[type="submit"]')!

    for (const blank of ['', '   ']) {
      await act(async () => { fireEvent.input(name, { target: { value: blank } }) })
      expect(submit.disabled).toBe(true)
      await act(async () => { fireEvent.submit(form) })
    }
    expect(writes(sent)).toEqual([])

    await act(async () => { fireEvent.input(name, { target: { value: '  laptop client ' } }) })
    expect(submit.disabled).toBe(false)
    await act(async () => { fireEvent.submit(form) })
    await waitFor(() => expect(container.textContent).toContain('token-once'))
    expect(writes(sent)).toEqual([ISSUE])
    // The server reads the members in this order and refuses another one.
    const body = JSON.parse(sent.find((request) => request.route === ISSUE)!.body!) as Record<string, unknown>
    expect(Object.keys(body)).toEqual(['name', 'scope', 'expires_at_ms'])
    expect(body.name).toBe('laptop client')
  })

  async function sendTwice() {
    const form = container.querySelector('form')!
    await act(async () => { fireEvent.input(form.querySelector('input')!, { target: { value: 'laptop' } }) })
    await act(async () => {
      fireEvent.submit(form)
      fireEvent.submit(form)
    })
  }

  it.each([
    [202, { pat_id: 'p-new', token: 'not-confirmed' }],
    [200, { pat_id: 'p-new', token: 'unconfirmed', error: 'try again' }],
    [200, { pat_id: '..', token: 'not-confirmed' }],
  ] as const)('checks the list once without showing a doubtful issue (%i)', async (status, body) => {
    const left = { now: [] as readonly unknown[] }
    const sent = await openWith(left, {
      [ISSUE]: () => {
        left.now = [wirePat('p-new')]
        return answer(body, status)
      },
    })
    await sendTwice()
    await waitFor(() => expect(rows()).toContain('p-new'))
    expect(container.querySelector('[data-testid="issued-pat-secret"]')).toBeNull()
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual([ISSUE])
    expect(sent.filter(r => r.route === LIST)).toHaveLength(2)
  })

  it('keeps an issue locked across pagehide without revealing a late token', async () => {
    const left = { now: [] as readonly unknown[] }
    let release!: (value: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    const sent = await openWith(left, { [ISSUE]: () => pending })
    await sendTwice()
    await act(async () => { window.dispatchEvent(new Event('pagehide')) })
    await act(async () => { fireEvent.submit(container.querySelector('form')!) })
    left.now = [wirePat('p-new')]
    await act(async () => { release(answer({ pat_id: 'p-new', token: 'late-token' })) })
    await waitFor(() => expect(rows()).toContain('p-new'))
    expect(container.querySelector('[data-testid="issued-pat-secret"]')).toBeNull()
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual([ISSUE])
  })

  it('hides the one-time display when a fresh list confirms revocation after a lost answer', async () => {
    const left = { now: [] as readonly unknown[] }
    const sent = await openWith(left, {
      [ISSUE]: () => {
        left.now = [wirePat('p-new')]
        return answer({ pat_id: 'p-new', token: 'token-once' })
      },
      'DELETE /api/v1/auth/pats/p-new': () => {
        left.now = [wirePat('p-new', { status: 'revoked' })]
        return answer(null, 202)
      },
    })
    await sendTwice()
    await waitFor(() => expect(rowButton('p-new')?.disabled).toBe(false))
    expect(container.querySelector('[data-testid="issued-pat-secret"]')).not.toBeNull()
    await act(async () => { fireEvent.click(rowButton('p-new')!) })
    await sayYes(container, '해지')
    await waitFor(() => expect(rowButton('p-new')).toBeUndefined())
    expect(container.querySelector('[data-testid="issued-pat-secret"]')).toBeNull()
    expect(writes(sent)).toEqual([ISSUE, 'DELETE /api/v1/auth/pats/p-new'])
  })

  it('lets a person end a token whose end the server gave up, and no token that is over', async () => {
    await openWith({
      now: [
        wirePat('p-pending', { status: 'revocation_pending' }),
        wirePat('p-revoked', { status: 'revoked' }),
        wirePat('p-expired', { status: 'expired' }),
      ],
    })
    expect(rowButton('p-pending')).toBeDefined()
    expect(rowButton('p-revoked')).toBeUndefined()
    expect(rowButton('p-expired')).toBeUndefined()
  })

  it.each([
    [409, { error: 'gone', code: 'pat_already_revoked', pat_id: 'p-2' }],
    [404, { error: 'this PAT is revoked already' }],
    [202, null],
  ] as const)('rechecks an unconfirmed revocation without clearing the open token (%i)', async (status, response) => {
    const left = { now: [wirePat('p-1')] as readonly unknown[] }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/pats/p-1': () => {
        left.now = [...left.now, wirePat('p-2')]
        return answer(response, status)
      },
    })
    await act(async () => { fireEvent.click(rowButton('p-1')!) })
    await sayYes(container, '해지')
    await waitFor(() => expect(rows()).toContain('p-2'))
    expect(rowButton('p-1')).toBeDefined()
    expect(container.querySelector('[role="alert"]')).not.toBeNull()
    expect(shellToasts.value).toHaveLength(0)
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/pats/p-1'])
  })

  it('takes a token that an Admin ended meanwhile as gone, not as a failure', async () => {
    const left = { now: [wirePat('p-1'), wirePat('p-2')] as readonly unknown[] }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/pats/p-1': () => {
        left.now = [wirePat('p-1', { status: 'revoked' }), wirePat('p-2')]
        return answer({ error: 'this PAT is revoked already', code: 'pat_already_revoked', pat_id: 'p-1' }, 409)
      },
    })
    await act(async () => { fireEvent.click(rowButton('p-1')!) })
    expect(writes(sent)).toEqual([])
    await sayYes(container, '해지')
    await waitFor(() => expect(rowButton('p-1')).toBeUndefined())
    expect(rowButton('p-2')).toBeDefined()
    expect(shellToasts.value.at(-1)?.tone).toBe('info')
    expect(container.querySelector('[role="alert"]')).toBeNull()
  })
})
