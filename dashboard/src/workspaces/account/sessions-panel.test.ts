// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { answer, answering, NO_CONTENT, RECORDED_SINCE_MS, UNUSED, wireSession, writes } from './credentials.test-fixture'
import { AccountWorkspace } from './index'
import { listSessions } from './credentials-wire'
import { formatUtcTime } from './words'

const LIST = 'GET /api/v1/auth/sessions'
const END_OTHERS = 'POST /api/v1/auth/sessions/end-others'
const HERE = wireSession('s-here', { current: true })

describe('Account → 프로필: 로그인한 곳', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-1' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  const panel = () => container.querySelector('[data-testid="account-sessions-panel"]')!
  const rows = () => [...panel().querySelectorAll('[data-session-id]')].map((row) => row.getAttribute('data-session-id'))
  const action = (name: string, root: ParentNode = panel()) => root.querySelector<HTMLButtonElement>(`[data-action="${name}"]`)
  const row = (id: string) => panel().querySelector(`[data-session-id="${id}"]`)!
  const alert = () => panel().querySelector('[role="alert"]')
  const press = (button: HTMLButtonElement | null) => act(async () => { fireEvent.click(button!) })

  /** The server holds `left`, and each answer to a list shows what it holds then. */
  async function openWith(
    left: { now: readonly unknown[] },
    answers: Readonly<Record<string, () => Response | Promise<Response>>> = {},
  ) {
    const sent = answering({
      [LIST]: () => answer({ recorded_since_ms: RECORDED_SINCE_MS, sessions: left.now }),
      ...answers,
    })
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'profile', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => expect(rows()).toHaveLength(left.now.length))
    return sent
  }

  it('shows a Player where they are signed in too', async () => {
    authSession.value = makePlayerSession()
    await openWith({ now: [HERE] })
    expect(rows()).toEqual(['s-here'])
  })

  it('offers to end every session but the one of this browser', async () => {
    await openWith({ now: [HERE, wireSession('s-other')] })
    expect(action('end', row('s-other'))).not.toBeNull()
    expect(action('end', row('s-here'))).toBeNull()
  })

  it('ends the session of the row and reads the list again', async () => {
    const left = { now: [HERE, wireSession('s/other')] as readonly unknown[] }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/sessions/s%2Fother': () => {
        left.now = [HERE]
        return new Response(null, { status: NO_CONTENT })
      },
    })
    await press(action('end', row('s/other')))
    await waitFor(() => expect(rows()).toEqual(['s-here']))
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/sessions/s%2Fother'])
    expect(sent.find((request) => request.route.startsWith('DELETE'))?.csrf).toBe('csrf-1')
  })

  it('reports an end that happened meanwhile only for the matching session', async () => {
    const left = { now: [HERE, wireSession('s-other')] as readonly unknown[] }
    await openWith(left, {
      'DELETE /api/v1/auth/sessions/s-other': () => {
        left.now = [HERE]
        return answer({ error: 'gone', code: 'session_already_ended', session_id: 's-other' }, 409)
      },
    })
    await press(action('end', row('s-other')))
    await waitFor(() => expect(rows()).toEqual(['s-here']))
    expect(alert()).toBeNull()
    expect(shellToasts.value.at(-1)?.tone).toBe('info')
  })

  it.each([
    [404, { error: 'gone' }],
    [409, { error: 'gone' }],
    [409, { error: 'gone', code: 'session_already_ended', session_id: 'different' }],
    [409, { error: 'gone', code: 'pat_already_revoked', pat_id: 's-other' }],
    [202, null],
    [200, { ok: true }],
  ] as const)('rechecks the list on an unconfirmed end (%i) without declaring the session gone', async (status, body) => {
    const left = { now: [HERE, wireSession('s-other')] as readonly unknown[] }
    const sent = await openWith(left, {
      'DELETE /api/v1/auth/sessions/s-other': () => {
        left.now = [...left.now, wireSession('another')]
        return answer(body, status)
      },
    })
    await press(action('end', row('s-other')))
    await waitFor(() => expect(rows()).toContain('another'))
    expect(rows()).toContain('s-other')
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/sessions/s-other'])
    expect(alert()).not.toBeNull()
    expect(shellToasts.value).toHaveLength(0)
  })

  it('does not join another reader still waiting on the pre-delete list', async () => {
    let reads = 0
    const old = [HERE, wireSession('s-other')]
    const list = (sessions: readonly unknown[]) => answer({ recorded_since_ms: RECORDED_SINCE_MS, sessions })
    let release!: (value: Response) => void
    const pending = new Promise<Response>(resolve => { release = resolve })
    const sent = await openWith({ now: old }, {
      [LIST]: () => {
        reads++
        return reads === 1 ? list(old) : reads === 2 ? pending : list([HERE])
      },
      'DELETE /api/v1/auth/sessions/s-other': () => { throw new TypeError('answer lost') },
    })
    const background = listSessions(new AbortController().signal)
    await waitFor(() => expect(reads).toBe(2))
    try {
      await press(action('end', row('s-other')))
      await waitFor(() => expect(rows()).not.toContain('s-other'))
    } finally {
      release(list(old))
      await background
    }
    expect(reads).toBe(3)
    expect(rows()).not.toContain('s-other')
    expect(alert()).not.toBeNull()
    expect(writes(sent)).toEqual(['DELETE /api/v1/auth/sessions/s-other'])
  })

  it('says that a session was not ended, and keeps its row', async () => {
    await openWith({ now: [HERE, wireSession('s-other')] }, {
      'DELETE /api/v1/auth/sessions/s-other': () => answer({ error: 'the log takes no records' }, 503),
    })
    await press(action('end', row('s-other')))
    await waitFor(() => expect(alert()?.textContent).toContain('the log takes no records'))
    await waitFor(() => expect(action('end', row('s-other'))?.disabled).toBe(false))
  })

  it('signs out elsewhere only after the confirmation', async () => {
    const left = { now: [HERE, wireSession('s-1'), wireSession('s-2')] as readonly unknown[] }
    const sent = await openWith(left, {
      [END_OTHERS]: () => {
        left.now = [HERE]
        return answer({ ended: 2 })
      },
    })
    await press(action('open-end-others'))
    expect(action('confirm-end-others')).not.toBeNull()
    expect(writes(sent)).toEqual([])
    await press(action('confirm-end-others'))
    await waitFor(() => expect(rows()).toEqual(['s-here']))
    expect(writes(sent)).toEqual([END_OTHERS])
    // Nothing is left to end, so the action is gone with its confirmation.
    expect(action('open-end-others')).toBeNull()
    expect(action('confirm-end-others')).toBeNull()
  })

  it('distinguishes unknown progress from zero and keeps the bulk action off until it has a list', async () => {
    const other = wireSession('s-other')
    let refused = false
    const sent = await openWith({ now: [HERE, other] }, {
      [LIST]: () => refused ? answer({ error: 'away' }, 503) : answer({ recorded_since_ms: RECORDED_SINCE_MS, sessions: [HERE, other] }),
      [END_OTHERS]: () => { refused = true; return answer({ ended: 0 }, 202) },
    })
    await press(action('open-end-others'))
    await press(action('confirm-end-others'))
    await waitFor(() => expect(action('open-end-others')?.disabled).toBe(true))
    expect(shellToasts.value).toHaveLength(0)
    expect(alert()?.textContent).toContain('확인하지 못했습니다')
    refused = false
    await press(panel().querySelector<HTMLButtonElement>('.refresh-btn'))
    await waitFor(() => expect(action('open-end-others')?.disabled).toBe(false))
    expect(writes(sent)).toEqual([END_OTHERS])
  })

  it('says how many ended when it stopped half way, and shows what is left', async () => {
    const left = { now: [HERE, wireSession('s-1'), wireSession('s-2'), wireSession('s-3')] as readonly unknown[] }
    await openWith(left, {
      [END_OTHERS]: () => {
        left.now = [HERE, wireSession('s-3')]
        return answer({ error: 'the log takes no records', ended: 2 }, 503)
      },
    })
    await press(action('open-end-others'))
    await press(action('confirm-end-others'))
    await waitFor(() => expect(rows()).toEqual(['s-here', 's-3']))
    expect(alert()?.textContent).toContain('2')
    expect(alert()?.textContent).toContain('the log takes no records')
  })

  it('keeps what it has read when it cannot be read again, and says why', async () => {
    await openWith({ now: [HERE, wireSession('s-other')] })
    answering({ [LIST]: () => answer({ error: 'the server is away' }, 503) })
    await press(panel().querySelector<HTMLButtonElement>('.refresh-btn'))
    await waitFor(() => expect(alert()?.textContent).toContain('the server is away'))
    expect(rows()).toEqual(['s-here', 's-other'])
  })

  it('says since when an unused session was not used', async () => {
    await openWith({ now: [HERE, wireSession('s-other', UNUSED)] })
    expect(row('s-other').textContent).toContain(formatUtcTime(RECORDED_SINCE_MS))
  })
})
