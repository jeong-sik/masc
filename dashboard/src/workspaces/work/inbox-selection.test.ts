import { toolReceipt } from '../../test-support/keeper-decision'
import { act, cleanup, fireEvent, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DEFAULT_POST_TIMEOUT_MS, WORK_READ_COALESCE_MS } from '../../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { rereadMountedViews, resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { inboxItemPath, ROUTE } from '../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../routes/router'
import { FastApprovalStrip } from '../../shell/fast-approval-strip'
import { pendingApprovals, refreshPendingHitl, resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  gqlDashboardGateData,
  gqlDashboardGatePendingItem,
  gqlKeeperAsksListData,
  isDashboardGateRead,
  isKeeperAsksOpenRead,
} from '../../test-support/gate-graphql'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
import { renderInShell as render } from '../../test-support/relay-shell'
import { stillClock } from '../../test-support/still-clock'
import { InboxTab } from './inbox-tab'

const json = (payload: unknown, status = 200) =>
  new Response(JSON.stringify(payload), { status, headers: { 'content-type': 'application/json' } })
const gateReceipt = (
  id: unknown,
  decision: unknown,
  auditReceipts: unknown = [{ event: 'resolved', recorded: true }],
) => json({ ok: true, id, decision, rule_id: null, rule_expires_at: null, audit_receipts: auditReceipts })

/** The server: the tools and the gates that wait, longest first, how it answers a read and a decision, and what was decided. */
// A wait keeps the time the server gave it when another row leaves the queue.
const issuedAt = { older: 1_699_999_999, build: 1_700_000_000, test: 1_700_000_002, deploy: 1_700_000_003 }
type ToolName = keyof typeof issuedAt
let tools: ToolName[]
let toolTimes: typeof issuedAt
let gates: string[]
let decisionRoutes: Map<string, string | null>
let gateReads: number
let answerRead: (rows: unknown) => Response | Promise<Response>
let answerGateRead: typeof answerRead
let answerDecision: (url: string, body: Record<string, unknown>) => Response | Promise<Response>
let decided: unknown[]
let clock: ReturnType<typeof stillClock>

const settle = () => act(async () => { for (let turn = 0; turn < 6; turn += 1) await new Promise((done) => setTimeout(done, 0)) })
const detail = () => document.querySelector<HTMLElement>('.md-detail')!
const heading = () => detail().querySelector('h2')?.textContent ?? null
const rows = () => [...document.querySelectorAll('.wk-row-title')].map((title) => title.textContent!.split(' ')[0])
const row = (name: string) => [...document.querySelectorAll<HTMLElement>('.wk-row-btn')].find((button) => button.textContent!.includes(name))!
const approve = () => within(detail()).queryByRole<HTMLButtonElement>('button', { name: /^승인/ })
const over = () => detail().querySelector('[data-testid="inbox-over"]')
const alertText = () => within(detail()).queryByRole('alert')?.textContent ?? null
const statusText = () => document.querySelector('.wk-toolbar-end [role="status"]')?.textContent ?? null
const press = async (target: HTMLElement | null) => {
  // A button takes no press in the moment after its item came on screen.
  clock.pass(500)
  await act(async () => {
    target!.focus()
    fireEvent.click(target!)
  })
  await settle()
}
const key = async (pressed: string) => {
  await act(async () => { fireEvent.keyDown(document.body, { key: pressed, code: `Key${pressed.toUpperCase()}` }) })
  await settle()
}

/** The stream came back, so every list on screen is read again. */
const reread = async () => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  rereadMountedViews()
  await act(() => vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS))
  vi.useRealTimers()
  await settle()
}

const Inbox = () => html`
  <${InboxTab} route=${currentRoute.value} entityId=${currentRoute.value.entityId} onNavigate=${navigate} onInspect=${() => {}} />
`
/** Lets time pass with nothing from the server in it. */
const wait = async (ms: number) => { await act(() => vi.advanceTimersByTimeAsync(ms)) }
/** Holds the answer to the next decision until the test gives it. */
const holdDecision = () => {
  let answer!: (response: Response) => void
  let posted: unknown
  answerDecision = (_url, body) => new Promise((resolve) => { posted = body; answer = resolve })
  return async (payload?: unknown, status?: number) => {
    await act(async () => { answer(json(payload === undefined ? toolReceipt(posted) : payload, status)) })
    await settle()
  }
}
const openInbox = async (address: string = ROUTE.workInbox) => {
  navigate(address)
  const view = render(html`<${Inbox} />`)
  await settle()
  return view
}

beforeEach(() => {
  resetAuthStateForTests()
  bumpSessionEpoch()
  authSession.value = makeSignedInSession({ role: 'admin' })
  resetObserverStateForTests()
  resetShellStateForTests()
  resetRelayEnvironmentForTest()
  resetRouterForTests(ROUTE.workInbox)
  resourceCache.clearAll()
  for (const side of ['clientHeight', 'clientWidth', 'offsetHeight', 'offsetWidth'] as const) {
    vi.spyOn(HTMLElement.prototype, side, 'get').mockReturnValue(600)
  }
  clock = stillClock()
  tools = ['build', 'test', 'deploy']
  toolTimes = { ...issuedAt }
  gates = []
  decisionRoutes = new Map()
  gateReads = 0
  answerRead = json
  answerGateRead = json
  answerDecision = (url, body) => url === '/api/v1/dashboard/gate/resolve'
    ? gateReceipt(body.id, body.decision)
    : json(toolReceipt(body))
  decided = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (['/api/v1/keepers/tool-approval', '/api/v1/dashboard/gate/resolve', '/api/v1/dashboard/gate/mode', '/api/v1/keepers/patchbay-review'].includes(url)) {
      const body = JSON.parse(String(init?.body)) as Record<string, unknown>
      decided.push(body.approval_id ?? body)
      return answerDecision(url, body)
    }
    if (isKeeperToolApprovalsRead(url)) {
      return answerRead({
        data: keeperToolApprovalsData(tools.map(tool => ({
          approvalId: tool, toolCallId: `call-${tool}`, keeperName: 'sangsu', tool, askedAt: toolTimes[tool],
        }))),
      })
    }
    if (isDashboardGateRead(url)) {
      gateReads += 1
      return answerGateRead({
        data: gqlDashboardGateData({
          approvalQueue: {
            __typename: 'DashboardGateApprovalQueueReady',
            items: gates.map((id, place) => gqlDashboardGatePendingItem({
              approvalId: id, keeperName: 'sangsu', toolName: id, sequence: place + 1, waitingSec: 100 - place,
              decisionRoute: decisionRoutes.has(id) ? decisionRoutes.get(id) : 'DASHBOARD_GATE',
            })),
          },
        }),
      })
    }
    if (isKeeperAsksOpenRead(url)) return json({ data: gqlKeeperAsksListData() })
    return json({ goals: [] })
  }))
})

afterEach(() => {
  vi.useRealTimers()
  cleanup()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetShellStateForTests()
  resetAuthStateForTests()
})

describe('the item the Inbox shows', () => {
  it.each([
    ['j', 'deploy'],
    ['k', 'build'],
  ])('stays when it is over elsewhere, without its buttons, until the reader goes on (%s)', async (pressed, next) => {
    await openInbox()
    await press(row('test'))
    tools = ['build', 'deploy']
    await reread()
    expect(rows()).toEqual(['build', 'deploy'])
    expect(heading()).toBe('test')
    expect(over()).not.toBeNull()
    expect(approve()).toBeNull()

    await act(async () => { fireEvent.keyDown(document.body, { key: 'Enter', code: 'Enter' }) })
    await key(pressed)
    expect(heading()).toBe(next)
    expect(approve()).not.toBeNull()
  })

  it('stays when one that waited longer comes in, and when the list cannot be read', async () => {
    await openInbox()
    expect(heading()).toBe('build')
    tools = ['older', ...tools]
    await reread()
    expect(rows()[0]).toBe('older')
    expect(heading()).toBe('build')

    answerRead = () => json({ error: 'restarting' }, 503)
    await reread()
    expect(rows()).toEqual(['older', 'build', 'test', 'deploy'])
    expect(heading()).toBe('build')
    expect(over()).toBeNull()
  })

  it('is still over while the Gate mode is on its way', async () => {
    await openInbox()
    await press(row('test'))
    tools = ['build', 'deploy']
    await reread()
    holdDecision()
    fireEvent.change(within(document.body).getByLabelText('작업 공간 Gate 모드'), { target: { value: 'auto_judge' } })
    await settle()
    expect(decided).toEqual([{ mode: 'auto_judge' }])
    expect(over()).not.toBeNull()
  })

  it('gives way to the one after it once it is decided, and does not come back with a list read before', async () => {
    await openInbox()
    await press(row('test'))
    for (const next of ['deploy', 'build']) {
      await press(approve())
      expect(heading()).toBe(next)
      expect(document.activeElement).toBe(detail().querySelector('h2'))
    }
    expect(decided).toEqual(['test', 'deploy'])
    expect(rows()).toEqual(['build'])

    await press(approve())
    expect(rows()).toEqual([])
    expect(heading()).toBeNull()
  })

  it('is left alone by an answer to a decision the reader went on from', async () => {
    await openInbox()
    const answer = holdDecision()
    await press(approve())
    await press(row('deploy'))
    await answer()
    expect(heading()).toBe('deploy')
    expect(document.activeElement).toBe(row('deploy'))
  })

  it.each([
    ['closed', true],
    ['on display until the next screen is ready', false],
  ])('does not call the reader back to the Inbox once a linked one is decided (%s)', async (_inbox, isClosed) => {
    navigate(inboxItemPath('tool_approval', 'test'))
    const address = currentRoute.value
    const view = render(html`<${InboxTab} route=${address} entityId=${address.entityId} onNavigate=${navigate} onInspect=${() => {}} />`)
    await settle()
    const answer = holdDecision()
    await press(approve())
    navigate(ROUTE.lanes)
    if (isClosed) view.unmount()
    await answer()
    expect(decided).toEqual(['test'])
    expect(currentRoute.value.path).toBe(ROUTE.lanes)
  })

  it('is not what the Inbox opens on again once it is decided, also when the reader left before the answer', async () => {
    const view = await openInbox()
    await press(row('test'))
    const answer = holdDecision()
    await press(approve())
    view.unmount()
    tools = ['build', 'deploy']
    await answer()
    await openInbox()
    expect(heading()).toBe('build')
  })

  it('follows the address: after a decision on a linked item it is the next one, and at the end the plain Inbox', async () => {
    gates = ['mail']
    await openInbox(inboxItemPath('tool_approval', 'test'))
    expect(heading()).toBe('test')
    for (const next of ['deploy', 'build']) {
      await press(approve())
      expect(heading()).toBe(next)
      expect(currentRoute.value.entityId).toBe(next)
      expect(document.activeElement).toBe(detail().querySelector('h2'))
    }
    await press(approve())
    expect(currentRoute.value.entityId).toBeUndefined()
    expect(currentRoute.value.path).toBe(ROUTE.workInbox)
    expect(heading()).toBe('mail')
    expect(document.activeElement).toBe(detail().querySelector('h2'))
  })

  it('leaves the focus where the reader took it while a decision was on its way', async () => {
    const elsewhere = document.body.appendChild(document.createElement('button'))
    await openInbox(inboxItemPath('tool_approval', 'test'))
    const answer = holdDecision()
    await press(approve())
    elsewhere.focus()
    await answer()
    expect(heading()).toBe('deploy')
    expect(document.activeElement).toBe(elsewhere)
    elsewhere.remove()
  })

  it('is there again when the reader comes back, also one that an address had opened', async () => {
    const view = await openInbox(inboxItemPath('tool_approval', 'deploy'))
    view.unmount()
    await openInbox()
    expect(heading()).toBe('deploy')
  })

  it('is there again when it had ended under a filter', async () => {
    const view = await openInbox()
    await press(within(document.body).getByRole('button', { name: /^도구 승인/ }))
    await press(row('test'))
    tools = ['build', 'deploy']
    await reread()
    view.unmount()
    await openInbox()
    expect(heading()).toBe('test')
    expect(over()).not.toBeNull()
  })

  it('moves to a row that a search shows', async () => {
    await openInbox()
    const search = document.querySelector<HTMLInputElement>('[data-shortcut-search]')!
    for (const [query, shown] of [['dep', 'deploy'], ['', 'deploy'], ['nothing like it', null], ['', 'deploy']] as const) {
      await act(async () => { fireEvent.input(search, { target: { value: query } }) })
      await settle()
      expect(heading()).toBe(shown)
    }
  })
})

describe('what the Inbox says of a decision', () => {
  it('stands with the item it is about', async () => {
    answerDecision = () => json({ error: 'not now' }, 503)
    await openInbox()
    await press(approve())
    expect(alertText()).toContain('not now')
    await press(row('deploy'))
    expect(alertText()).toBeNull()
    await press(row('build'))
    expect(alertText()).toContain('not now')
    expect(shellToasts.value).toEqual([])
  })

  it.each([
    ['another item is on screen', async () => { await press(row('deploy')) }],
    ['the Inbox is closed', async () => { cleanup() }],
  ])('is a toast when it failed and %s', async (_why, goAway) => {
    const answer = holdDecision()
    await openInbox()
    await press(approve())
    await goAway()
    await answer({ error: 'not now' }, 503)
    expect(shellToasts.value.map(({ tone, message }) => [tone, message.includes('not now')])).toEqual([['error', true]])
    expect(document.querySelector('.md-detail [role="alert"]')).toBeNull()
  })
})

describe.each(['tool', 'gate'] as const)('a %s decision across Inbox visits', kind => {
  function queue(...names: ToolName[]) {
    tools = kind === 'tool' ? names : []
    gates = kind === 'gate' ? names : []
  }
  const receipt = () => kind === 'tool' ? undefined : gateReceipt('build', 'approve').json()
  const decision = () => kind === 'tool' ? 'build' : expect.objectContaining({ id: 'build', decision: 'approve' })

  async function leaveWhileSending() {
    queue('build', 'test')
    const view = await openInbox()
    const answer = holdDecision()
    await press(approve())
    expect(decided).toEqual([decision()])
    view.unmount()
    return answer
  }

  it('does not take a missing row for a receipt', async () => {
    const answer = await leaveWhileSending()
    queue('test')
    await openInbox()
    await reread()
    expect(rows()).toEqual(['test'])
    expect(heading()).toBe('build')
    expect(approve()).toMatchObject({ disabled: true })
    expect(over()).toBeNull()
    await answer(await receipt())
    expect(heading()).toBe('test')
    expect(decided).toEqual([decision()])
  })

  it('does not pick a stale first row after its receipt arrived while the Inbox was closed', async () => {
    const answer = await leaveWhileSending()
    queue('test')
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    const read = vi.fn(async (payload: unknown) => {
      await held
      return json(payload)
    })
    if (kind === 'tool') answerRead = read
    else answerGateRead = read
    await answer(await receipt())
    expect(read).toHaveBeenCalled()
    await openInbox()
    try {
      expect(heading()).not.toBe('build')
    } finally {
      await act(async () => { release() })
    }
    await vi.waitFor(() => expect(rows()).toEqual(['test']))
    expect(heading()).toBe('test')
    expect(approve()).toMatchObject({ disabled: false })
    expect(over()).toBeNull()
    expect(decided).toEqual([decision()])
  })

  it('allows a new attempt on the same request after the server refuses the first', async () => {
    const answer = await leaveWhileSending()
    await openInbox()
    expect(approve()).toMatchObject({ disabled: true })
    await answer({ error: 'decision rejected' }, 400)
    expect(heading()).toBe('build')
    expect(approve()).toMatchObject({ disabled: false })
    const retry = holdDecision()
    await press(approve())
    expect(decided).toEqual([decision(), decision()])
    queue('test')
    await retry(await receipt())
    expect(heading()).toBe('test')
    expect(over()).toBeNull()
  })
})

describe('the same tool approval in the Inbox and the quick strip', () => {
  const quick = () => within(document.querySelector<HTMLElement>('[data-testid="fast-approval-strip"]')!)
  const stripButton = () => quick().getByRole<HTMLButtonElement>('button', { name: /^승인 Y/ })

  async function both() {
    tools = ['build', 'test']
    await refreshPendingHitl(undefined, { sources: ['approvals'] })
    const strip = render(html`<${FastApprovalStrip} />`)
    await openInbox()
    expect(heading()).toBe('build')
    expect(stripButton().disabled).toBe(false)
    return strip
  }

  it.each(['Inbox', 'strip'] as const)('sends just once when the %s sends first', async first => {
    const strip = await both()
    let finish!: () => void
    const held = new Promise<void>(resolve => { finish = resolve })
    answerDecision = async (_url, body) => { await held; return json(toolReceipt(body)) }
    try {
      await press(first === 'Inbox' ? approve() : stripButton())
      expect(decided).toEqual(['build'])
      // Remount the strip. A local ref on the original buttons is gone.
      strip.unmount()
      render(html`<${FastApprovalStrip} />`)
      clock.pass(500)
      fireEvent.keyDown(window, { key: 'n', code: 'KeyN' })
      fireEvent.click(approve()!)
      fireEvent.click(stripButton())
      expect(decided).toEqual(['build'])
      expect(approve()).toMatchObject({ disabled: true })
      expect(stripButton().disabled).toBe(true)
    } finally {
      tools = ['test']
      await act(async () => { finish() })
    }
    await vi.waitFor(() => expect(heading()).toBe('test'))
    expect(pendingApprovals.value.map(row => row.approvalId)).toEqual(['test'])
    expect(over()).toBeNull()
    expect(decided).toEqual(['build'])

    expect(quick().getByText('test', { selector: 'code.ap-fast-tool' })).toBeTruthy()
    // The same next request must be answerable without unlocking a changed revision.
    expect(stripButton().disabled).toBe(false)
    answerDecision = (_url, body) => {
      tools = []
      return json(toolReceipt(body))
    }
    await press(stripButton())
    expect(decided).toEqual(['build', 'test'])
  })

  it('will not send an unconfirmed Inbox decision again while the first Shell read is still out', async () => {
    tools = ['build', 'test']
    await openInbox()
    expect(pendingApprovals.value).toEqual([])
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    const reading = vi.fn(async (payload: unknown) => {
      await held
      return json(payload)
    })
    answerRead = reading
    answerDecision = () => json({ error: 'delivery failed' }, 503)
    try {
      await press(approve())
      expect(reading).toHaveBeenCalledOnce()
      expect(decided).toEqual(['build'])
      const again = detail().querySelector<HTMLButtonElement>('.wk-btn-ok')
      if (again) await press(again)
      expect(decided).toEqual(['build'])
    } finally {
      await act(async () => { release() })
    }
    await vi.waitFor(() => expect(approve()?.disabled).toBe(false))
    answerDecision = (_url, body) => json(toolReceipt(body))
    await press(approve())
    expect(decided).toEqual(['build', 'build'])
  })

  it('retires a stale Inbox action if a lost strip receipt is followed by an empty queue', async () => {
    await both()
    answerDecision = () => {
      tools = []
      return json({ error: 'delivery failed' }, 503)
    }
    await press(stripButton())
    await vi.waitFor(() => expect(pendingApprovals.value).toEqual([]))
    expect(heading()).toBe('build')
    expect(over()).not.toBeNull()
    expect(approve()).toBeNull()
    expect(decided).toEqual(['build'])
  })

  it('uses one fresh queue read after a lost reply and keeps a different POST in flight', async () => {
    await both()
    const finishBuild = holdDecision()
    await press(approve())
    try {
      await press(row('test'))
      const read = vi.fn((payload: unknown) => json(payload))
      answerRead = read
      answerDecision = () => json({ error: 'delivery failed' }, 503)
      await press(approve())
      await vi.waitFor(() => expect(approve()?.disabled).toBe(false))
      expect(read).toHaveBeenCalledOnce()
      expect(heading()).toBe('test')
      await press(row('build'))
      expect(approve()?.disabled).toBe(true)
      expect(stripButton().disabled).toBe(true)
      expect(decided).toEqual(['build', 'test'])
    } finally {
      tools = ['test']
      await finishBuild()
    }
    expect(heading()).toBe('test')
    expect(approve()?.disabled).toBe(false)
  })

  it('offers only a read in the Inbox after the strip lost its receipt and the recheck failed', async () => {
    await both()
    answerDecision = () => json({ error: 'delivery failed' }, 503)
    answerRead = () => json({ data: {} })
    await press(stripButton())
    const retry = await within(detail()).findByRole('button', { name: '승인 목록 다시 읽기' })
    expect(detail().querySelector('.wk-btn-ok')).toBeNull()
    expect(detail().querySelector('.wk-btn-danger')).toBeNull()
    expect(heading()).toBe('build')
    expect(decided).toEqual(['build'])

    answerRead = json
    await press(retry)
    await vi.waitFor(() => expect(approve()?.disabled).toBe(false))
    expect(decided).toEqual(['build'])
    answerDecision = (_url, body) => {
      tools = ['test']
      return json(toolReceipt(body))
    }
    await press(approve())
    await vi.waitFor(() => expect(heading()).toBe('test'))
    expect(decided).toEqual(['build', 'build'])
  })

  it('keeps a replacement with the same ID when an earlier revision is accepted', async () => {
    await both()
    const answer = holdDecision()
    await press(approve())
    // Same id and position, new request. The previous receipt must not consume it.
    toolTimes.build = issuedAt.build + 1
    await reread()
    await act(async () => { await refreshPendingHitl(undefined, { sources: ['approvals'] }) })
    const replacement = pendingApprovals.value.find(row => row.approvalId === 'build')
    expect(replacement?.askedAt).toBe(toolTimes.build)
    await answer()
    expect(heading()).toBe('build')
    expect(over()).toBeNull()
    expect(rows()).toContain('build')
    expect(pendingApprovals.value).toContainEqual(replacement)
    expect(stripButton().disabled).toBe(true)
    clock.pass(500)
    fireEvent.keyDown(window, { key: 'n', code: 'KeyN' })
    expect(decided).toEqual(['build'])
  })
})

describe('a decision on its way', () => {
  it('holds up no other request, and what comes of each stands with its own', async () => {
    await openInbox()
    const answer = holdDecision()
    await press(approve())
    expect(approve()).toMatchObject({ disabled: true })

    await press(row('test'))
    expect(approve()).toMatchObject({ disabled: false })
    answerDecision = () => json({ error: 'not now' }, 409)
    await press(approve())
    expect(decided).toEqual(['build', 'test'])
    expect(alertText()).toContain('not now')

    await answer()
    expect(rows()).toEqual(['test', 'deploy'])
    expect(heading()).toBe('test')
    expect(alertText()).toContain('not now')
  })

  it('is given up when no answer comes. It may stand, so it is not called a failure, and it can be made again', async () => {
    await openInbox()
    clock.pass(500)
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    holdDecision()
    await act(async () => { fireEvent.click(approve()!) })
    await wait(DEFAULT_POST_TIMEOUT_MS - 1)
    expect(approve()).toMatchObject({ disabled: true })
    await wait(1)
    vi.useRealTimers()
    await settle()
    expect(alertText()).not.toBeNull()
    expect(alertText()).not.toContain('실패')

    answerDecision = (_url, body) => json(toolReceipt(body))
    await press(approve())
    expect(decided).toEqual(['build', 'build'])
    expect(rows()).toEqual(['test', 'deploy'])
  })
})

it('leaves the caret in the reason being written when its request ends elsewhere, and still says why a press failed', async () => {
  tools = []
  gates = ['mail', 'post']
  await openInbox()
  const reason = within(detail()).getByRole<HTMLInputElement>('textbox')
  answerDecision = () => {
    gates = ['post']
    return json({ error: 'already gone' }, 404)
  }
  clock.pass(500)
  await act(async () => {
    reason.focus()
    fireEvent.input(reason, { target: { value: '받는 사람이' } })
    fireEvent.click(approve()!)
  })
  await settle()
  expect(rows()).toEqual(['post'])
  expect(heading()).toBe('mail')
  expect(over()).not.toBeNull()
  expect(alertText()).toContain('already gone')
  expect(document.activeElement).toBe(reason)
  expect(reason).toMatchObject({ value: '받는 사람이', readOnly: true, disabled: false })
})

it('a personal Keeper review has its own route and grants no other decisions', async () => {
  authSession.value = makeSignedInSession({ role: 'worker' })
  tools = []
  gates = ['outside_text', 'deploy']
  decisionRoutes.set('outside_text', 'KEEPER_REVIEW')
  decisionRoutes.set('deploy', null)
  const paths: string[] = []
  answerDecision = (url, body) => {
    paths.push(url)
    gates = ['deploy']
    return gateReceipt(body.id, body.decision)
  }
  await openInbox()
  expect(approve()?.disabled).toBe(false)
  expect(within(detail()).queryByRole('checkbox')).toBeNull()
  await press(approve())
  expect(paths).toEqual(['/api/v1/keepers/patchbay-review'])
  expect(decided).toEqual([expect.objectContaining({ id: 'outside_text', decision: 'approve', remember_rule: false })])
  expect(heading()).toBe('deploy')
  expect(approve()?.disabled).toBe(true)
})

it('keeps the reason for a rejection with its request, and asks for one where it is missing', async () => {
  tools = []
  gates = ['mail', 'post']
  await openInbox()
  const reason = () => within(detail()).getByRole<HTMLInputElement>('textbox')
  const reject = () => within(detail()).getByRole('button', { name: /^거절/ })
  await act(async () => { fireEvent.input(reason(), { target: { value: '받는 사람이 달라요' } }) })
  await press(row('post'))
  expect(reason().value).toBe('')
  await press(reject())
  expect(decided).toEqual([])
  expect(alertText()).not.toBeNull()
  expect(document.activeElement).toBe(reason())

  await press(row('mail'))
  expect(alertText()).toBeNull()
  await press(reject())
  expect(decided).toEqual([expect.objectContaining({ id: 'mail', decision: 'reject', reason: '받는 사람이 달라요' })])
})

describe('Gate resolution receipt verification', () => {
  it.each<[string, unknown]>([
    ['non-object JSON (null)', null],
    ['non-object JSON (array)', []],
    ['non-object JSON (string)', 'ok'],
    ['object missing audit_receipts', { ok: true, id: 'mail', decision: 'approve', rule_id: null, rule_expires_at: null }],
    ['receipt for another request', { ok: true, id: 'post', decision: 'approve', rule_id: null, rule_expires_at: null, audit_receipts: [] }],
    ['opposite decision', { ok: true, id: 'mail', decision: 'reject', rule_id: null, rule_expires_at: null, audit_receipts: [] }],
    ['non-array audit_receipts', { ok: true, id: 'mail', decision: 'approve', rule_id: null, rule_expires_at: null, audit_receipts: 'none' }],
    ['invalid audit receipt entry', { ok: true, id: 'mail', decision: 'approve', rule_id: null, rule_expires_at: null, audit_receipts: [{ event: 'resolved', recorded: 'yes' }] }],
    ['unconfirmed ok flag', { ok: false, id: 'mail', decision: 'approve', rule_id: null, rule_expires_at: null, audit_receipts: [{ event: 'resolved', recorded: true }] }],
  ])('treats a 2xx Gate response with %s as unconfirmed, reloads, and keeps the item until a valid receipt arrives', async (_kind, payload) => {
    tools = []
    gates = ['mail', 'post']
    await openInbox(inboxItemPath('channel_gate', 'mail'))
    expect(heading()).toBe('mail')
    expect(rows()).toEqual(['mail', 'post'])

    const readsBefore = gateReads
    answerDecision = () => json(payload)
    await press(approve())

    expect(decided).toEqual([expect.objectContaining({ id: 'mail', decision: 'approve' })])
    expect(alertText()).not.toBeNull()
    expect(statusText()).toBeNull()
    expect(shellToasts.value).toEqual([])
    expect(gateReads).toBe(readsBefore + 1)
    const latestRead = vi.mocked(fetch).mock.calls.filter(([input]) => isDashboardGateRead(String(input))).at(-1)
    expect(latestRead?.[1]?.cache).toBe('no-store')
    expect(rows()).toEqual(['mail', 'post'])
    expect(heading()).toBe('mail')
    expect(currentRoute.value.entityId).toBe('mail')
    expect(approve()).toMatchObject({ disabled: false })

    // A subsequent valid Gate receipt succeeds, marks decided, and advances to the next item.
    answerDecision = () => gateReceipt('mail', 'approve')
    await press(approve())

    expect(decided).toHaveLength(2)
    expect(alertText()).toBeNull()
    expect(shellToasts.value).toEqual([])
    expect(rows()).toEqual(['post'])
    expect(heading()).toBe('post')
    expect(currentRoute.value.entityId).toBe('post')
  })

  it('reloads without navigating away or claiming success when the server resolved the Gate item before an unreadable 2xx', async () => {
    tools = []
    gates = ['mail', 'post']
    await openInbox(inboxItemPath('channel_gate', 'mail'))
    const readsBefore = gateReads
    answerDecision = () => {
      gates = ['post']
      return json({ ok: true })
    }
    await press(approve())

    expect(gateReads).toBe(readsBefore + 1)
    expect(alertText()).not.toBeNull()
    expect(statusText()).toBeNull()
    expect(shellToasts.value).toEqual([])
    expect(rows()).toEqual(['post'])
    expect(heading()).toBe('mail')
    expect(currentRoute.value.entityId).toBe('mail')
    expect(over()).not.toBeNull()
  })

  it('accepts a valid Gate receipt with a recorded audit append failure and still advances', async () => {
    tools = []
    gates = ['mail', 'post']
    await openInbox(inboxItemPath('channel_gate', 'mail'))
    answerDecision = () => gateReceipt('mail', 'approve', [
      { event: 'resolved', recorded: false, stage: 'append', detail: 'disk full' },
    ])
    await press(approve())

    expect(document.querySelector('.wk-inbox-shell > [role="alert"]')).not.toBeNull()
    expect(statusText()).toBeNull()
    expect(shellToasts.value).toEqual([])
    expect(rows()).toEqual(['post'])
    expect(heading()).toBe('post')
    expect(currentRoute.value.entityId).toBe('post')
  })
})
