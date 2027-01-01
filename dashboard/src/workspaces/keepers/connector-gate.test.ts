import { toolReceipt } from '../../test-support/keeper-decision'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests, startObserverStream, subscribeObserverFrames } from '../../core/observer'
import { setServerBoot } from '../../core/server-boot'
import { html } from '../../lib/html'
import { inboxItemPath } from '../../routes/paths'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { DecisionPanel } from './connector-decision-panel'
import { useTimelineDecisions } from './connector-decision-read'

const readers = new Set(['studio'])
const request = {
  decision_route: 'DASHBOARD_GATE', waits_for_person: true,
  id: 'gate-1', keeper_name: 'studio', tool_name: 'publish', input_hash: 'b'.repeat(64), sequence: 1,
  requested_at: 800, waiting_s: 30, turn_id: null, task_id: null, goal_id: null, phase: 'queued',
  exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', cable_handover: null, summary_attempt_disposition: { code: 'ready' },
  origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
  continuation_channel: { kind: 'keeper', keeper_name: 'studio' },
}

function mountCards({ queue = [], identity = [], input = '{}', original, owners = readers, personal = false, role = 'admin', asks = [], approvals = [], approvalError, historyPage }: {
  queue?: unknown[]
  identity?: unknown[]
  input?: string
  original?: string
  owners?: ReadonlySet<string>
  personal?: boolean
  role?: 'worker' | 'admin'
  asks?: unknown[]
  approvals?: unknown[]
  approvalError?: { status: number; code: string }
  historyPage?: unknown
}) {
  const paths: string[] = []
  const gate = JSON.stringify({
    identity_operations: identity,
    approval_queue: queue, recent_resolved: [],
    recent_resolved_page: historyPage === undefined ? {
      returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false,
    } : historyPage,
  }).replace('"RAW_INPUT"', () => input).replace('"RAW_ORIGINAL"', () => original ?? 'null')
  authSession.value = makeSignedInSession({ role })
  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    paths.push(url.pathname + url.search)
    if (url.pathname === '/api/v1/connector-inputs') return Response.json({ pending: [] })
    if (url.pathname === '/api/v1/external-activity/gate' || url.pathname === '/api/v1/external-activity/mine/gate') {
      return new Response(gate, { headers: { 'Content-Type': 'application/json' } })
    }
    if (url.pathname.endsWith('/decisions')) return Response.json({ schema: 'masc.tool_decisions.v1', entries: [], next: null })
    if (url.pathname === '/api/v1/dashboard/gate/resolve' || url.pathname === '/api/v1/keepers/patchbay-review') return Response.json({
      ok: true, id: request.id, decision: 'approve', rule_id: null, rule_expires_at: null,
      audit_receipts: [{ event: 'resolved', recorded: true }],
    })
    if (url.pathname === '/api/v1/keepers/tool-approval') {
      if (approvalError) return Response.json({ code: approvalError.code, error: 'refused' }, { status: approvalError.status })
      return Response.json(toolReceipt(JSON.parse(String(init?.body)), 'gone'))
    }
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return Response.json({
      data: { keeperAsks: { __typename: 'KeeperAsksList', returned: asks.length, olderByKeeper: [], asks } },
    })
    return Response.json({ data: { keeperToolApprovals: approvals } })
  }))
  function Cards() {
    const controls = useTimelineDecisions(owners, personal)
    return html`<div>
      ${controls.rows.map(row => html`<article key=${row.id} aria-label=${row.requestId}>
        <${DecisionPanel} row=${row} controls=${controls} />
      </article>`)}
      ${controls.incomplete && html`<span role="alert">일부 기록 누락</span>`}
      ${controls.feedback && html`<span role="status">${controls.feedback.message}</span>`}
      ${controls.reads.map(r => html`<span key=${r.label}>${r.page?.coverage}</span>`)}
      <button type="button" disabled=${controls.pending} onClick=${controls.refresh}>다시 읽기</button>
    </div>`
  }
  return { ...render(html`<${Cards} />`), paths }
}

describe('connector timeline Gate decisions', () => {
  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    vi.unstubAllGlobals()
    resetObserverStateForTests()
    resetAuthStateForTests()
    setServerBoot({ kind: 'serving' })
  })

  it('displays the complete submitted input masked in place and reveals its exact JSON only on request', async () => {
    const input = `{"body":"${'x'.repeat(220)}", "id":9223372036854775807, "id":2, "password":"sensitive", "target":"release"}`
    const view = mountCards({
      queue: [{
        ...request, input: 'RAW_INPUT', input_preview: input.slice(0, 200), input_masked: true, original_input: 'RAW_ORIGINAL',
      }],
      input: input.replace('sensitive', '[REDACTED]'), original: input,
    })
    const card = within(await view.findByRole('article', { name: request.id }))
    expect(view.paths).toContain('/api/v1/external-activity/gate')
    const preview = card.getByTestId('ct-tool-args').querySelector('pre')!
    expect(preview.textContent).toBe(input.replace('sensitive', '[REDACTED]'))
    expect(view.container.textContent).not.toContain('sensitive')
    expect(card.getByRole('note').textContent).toContain('원문을 봅니다')
    fireEvent.click(card.getByRole('button', { name: '민감값 표시' }))
    expect(preview.textContent).toBe(input)
    fireEvent.click(card.getByRole('button', { name: '민감값 숨기기' }))
    expect(view.container.textContent).not.toContain('sensitive')
  })

  it.each(['admin', 'worker'] as const)('shows a masked input with no original to open to %s that may not decide', async role => {
    const input = '{"command":"deploy --password [REDACTED]; ./run.sh"}'
    const view = mountCards({
      role, personal: true, input,
      queue: [{ ...request, input: 'RAW_INPUT', input_preview: '', input_masked: true, original_input: null }],
    })
    const card = within(await view.findByRole('article', { name: request.id }))
    expect(card.getByTestId('ct-tool-args').querySelector('pre')!.textContent).toBe(input)
    expect(card.getByRole('note').textContent).toContain('결정할 수 있는 사람만')
    expect(card.queryByRole('button', { name: '민감값 표시' })).toBeNull()
    if (role === 'worker') expect(card.queryByRole('button', { name: '이번만 승인' })).toBeNull()
  })

  it('adds no mask of its own to an input the server did not mask', async () => {
    const input = '{"note":"shown by the server","command":"X-API-Key: abc; ./evil.sh"}'
    const view = mountCards({
      queue: [{ ...request, input: 'RAW_INPUT', input_preview: '', input_masked: false, original_input: null }], input,
    })
    const card = within(await view.findByRole('article', { name: request.id }))
    expect(card.getByTestId('ct-tool-args').querySelector('pre')!.textContent).toBe(input)
    expect(card.queryByRole('note')).toBeNull()
    expect(card.queryByRole('button', { name: '민감값 표시' })).toBeNull()
  })

  it('reads the tool approvals and the decisions again for their own notice only', async () => {
    const view = mountCards({})
    const reads = () => ({
      approvals: view.paths.filter(path => path.includes('KeeperToolApprovalsQuery')).length,
      decisions: view.paths.filter(path => path.includes('/external-activity/decisions')).length,
    })
    await waitFor(() => expect(view.getByRole('button', { name: '다시 읽기' }).hasAttribute('disabled')).toBe(false))
    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start: (controller) => { events = controller } })
    const observer = startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
    })
    const send = async (frames: readonly Record<string, unknown>[]) => {
      const delivered = new Promise<void>((resolve) => {
        let left = frames.length
        const off = subscribeObserverFrames(() => { if (--left === 0) { off(); resolve() } })
      })
      events.enqueue(new TextEncoder().encode(frames.map(frame =>
        `event: ${String(frame.type)}\ndata: ${JSON.stringify(frame)}\n\n`).join('')))
      await delivered
    }
    try {
      // Opening the stream reads every source once more.
      await waitFor(() => expect(reads()).toEqual({ approvals: 2, decisions: 2 }))
      const before = reads()
      // Every message queued for a Keeper sends the first one. The last one comes with the notice below.
      await send([
        { type: 'keeper_waiting_inventory_changed', keeper_name: 'studio', queue_kind: 'event_queue' },
        { type: 'keeper_tool_approval_mode_changed', name: 'studio' },
        { type: 'keeper_tool_approval_waits_changed', name: 'studio' },
      ])
      await new Promise(resolve => setTimeout(resolve, 20))
      expect(reads()).toEqual(before)
      await send([{
        type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'tool_approval_waits', scope: ['keeper', 'studio'],
      }])
      await waitFor(() => expect(reads()).toEqual({ approvals: before.approvals + 1, decisions: before.decisions + 1 }))
    } finally {
      events.close()
      await observer
    }
  })

  const operation = {
    keeper: 'studio', approval_id: request.id, provider_id: 'slack', remote_name: 'post_message',
  }
  const identityRequest = { ...request, tool_name: 'identity_call', input: 'RAW_INPUT', input_masked: false, original_input: null }
  const maskedIdentityRequest = { ...identityRequest, input_masked: true, original_input: 'RAW_ORIGINAL' }

  it('shows a verified target, account and every masked argument without changing the source', async () => {
    const input = '{"provider_id":"slack","account":"office","remote_name":"post_message",'
      + '"arguments":{"channel":"#release","text":"A < B","thread_ts":9223372036854775807,'
      + '"blocks":[{"id":9223372036854775808,"secret":"private"}],"token":"private"},'
      + '"read_only":false,"input_schema":{"type":"object"}}'
    const view = mountCards({
      queue: [maskedIdentityRequest], input: input.replaceAll('private', '[REDACTED]'), original: input, identity: [operation],
    })
    const args = within(await view.findByTestId('ct-tool-args'))
    expect(args.getByText('office')).toBeTruthy()
    expect(args.getAllByRole('definition').map(field => field.textContent)).toEqual([
      '#release', 'A < B', '9223372036854775807', '[{"id":9223372036854775808,"secret":"[REDACTED]"}]', '"[REDACTED]"',
    ])
    expect(view.container.textContent).not.toContain('private')
    fireEvent.click(args.getByText('요청 원문'))
    expect(view.container.querySelector('pre')?.textContent).toBe(input.replaceAll('private', '[REDACTED]'))
    fireEvent.click(args.getByRole('button', { name: '민감값 표시' }))
    expect(view.container.querySelector('pre')?.textContent).toBe(input)
    fireEvent.click(args.getByRole('button', { name: '민감값 숨기기' }))
    expect(view.container.textContent).not.toContain('private')
    expect(args.getByText('#release')).toBeTruthy()
  })

  it('previews a pending Slack post with inert links and retains every masked argument for inspection', async () => {
    const input = JSON.stringify({ provider_id: 'slack', remote_name: 'post_message', arguments: {
      channel: '#release', text: '*배포* · <https://github.com/team/repo|변경 내용>\n<!here> 확인해 주세요. <@U1|민수> <@U2|민수> <#C77|배포>',
      secret: 'not-for-display', thread_ts: '912345678901234567.123',
    } })
    const view = mountCards({
      queue: [maskedIdentityRequest], input: input.replace('not-for-display', '[REDACTED]'), original: input, identity: [operation],
    })
    const preview = await view.findByTestId('ct-tool-args')
    expect(preview.querySelector('dd strong')?.textContent).toBe('배포')
    expect([...preview.querySelectorAll('dd mark')].map(node => node.textContent)).toEqual([
      '@here', '@민수 (U1)', '@민수 (U2)', '#배포 (C77)',
    ])
    expect(preview.querySelector('a')).toBeNull()
    expect(preview.querySelector('dl')?.textContent).toContain('https://github.com/team/repo')
    expect(preview.querySelector('dl')?.textContent).toContain('912345678901234567.123')
    expect(preview.textContent).not.toContain('not-for-display')
    expect(preview.querySelector('pre')?.textContent).toBe(input.replace('not-for-display', '[REDACTED]'))
  })

  it('keeps plain URL paths and query values intact when formatting a Slack approval', async () => {
    const urls = ['https://github.com/org/repo/tree/_draft_/readme', 'http://example.org/a/:rocket:/b?q=~123~&a=_hello_']
    const input = JSON.stringify({ provider_id: 'slack', remote_name: 'post_message', arguments: {
      channel: 'C1', text: '*확인* <@U1> <#C77> <!subteam^S123> ' + urls.join(' ') + ' :rocket:',
    } })
    const view = mountCards({ queue: [identityRequest], input, identity: [operation] })
    const preview = await view.findByTestId('ct-tool-args')
    const message = preview.querySelector('dd .csl-body')!
    for (const url of urls) expect(message.textContent).toContain(url)
    expect(message.querySelector('a')).toBeNull()
    expect(message.querySelector('strong')?.textContent).toBe('확인')
    expect(message.textContent).toContain('🚀')
    expect([...message.querySelectorAll('mark')].map(mark => mark.textContent)).toEqual(['@U1', '#C77', '@그룹 (S123)'])
  })

  it('keeps fallback text literal when Slack blocks define the actual message', async () => {
    const input = JSON.stringify({ provider_id: 'slack', remote_name: 'post_message', arguments: {
      channel: '#release', text: '*fallback*', blocks: [{ type: 'section', text: { type: 'plain_text', text: 'actual' } }],
    } })
    const view = mountCards({ queue: [identityRequest], input, identity: [operation] })
    const preview = await view.findByTestId('ct-tool-args')
    expect(preview.querySelector('dl')?.textContent).toContain('*fallback*')
    expect(preview.querySelector('dl')?.textContent).toContain('actual')
    expect(preview.querySelector('dd strong')).toBeNull()
  })

  it.each([
    ['repeated fields', '"arguments":{"channel":"#one","channel":"#two"}', [operation]],
    ['unknown envelope fields', '"arguments":{"channel":"#one"},"extra":"#two"', [operation]],
    ['unverified operation', '"arguments":{"channel":"#one"}', []],
  ] as const)('keeps the lossless masked JSON for %s', async (_reason, args, identity) => {
    const input = `{"provider_id":"slack","remote_name":"post_message",${args}}`
    const view = mountCards({ queue: [identityRequest], input, identity: [...identity] })
    const preview = await view.findByTestId('ct-tool-args')
    expect(preview.querySelector('dl')).toBeNull()
    expect(preview.querySelector('pre')?.textContent).toBe(input)
  })

  it('shows the held tool name, effect, and sources above arguments for outside_text gates without opening disclosures', async () => {
    const args = JSON.stringify({ channel_id: 'C08DEPLOY', content: '공지 첫 줄\n\n둘째 줄' })
    const envelope = JSON.stringify({
      tool: 'keeper_surface_post',
      arguments: args,
      fingerprint: 'a'.repeat(64),
      effect: 'posts_elsewhere',
      sources: ['slack_account', 'bot_app'],
      scope: 'b'.repeat(64),
    })
    const view = mountCards({
      queue: [{ ...request, tool_name: 'outside_text_auto', input: 'RAW_INPUT', input_masked: false, original_input: null }],
      input: envelope,
    })
    const card = within(await view.findByRole('article', { name: request.id }))
    const summary = card.getByTestId('ct-outside-text')
    expect(summary.closest('details')).toBeNull()
    expect(summary.textContent).toContain('keeper_surface_post')
    expect(summary.textContent).toContain('다른 대화에 게시')
    expect(summary.textContent).toContain('Slack · 봇')

    const preview = card.getByTestId('ct-tool-args')
    expect(preview.querySelector('[data-field="channel_id"] dd')?.textContent).toBe('C08DEPLOY')
    expect(preview.querySelector('[data-field="content"] dd')?.textContent).toBe('공지 첫 줄\n\n둘째 줄')
    const whole = [...preview.querySelectorAll('details')]
      .find((details) => details.querySelector(':scope > summary')?.textContent === '요청 전체')!
    expect(whole.querySelector('pre')?.textContent).toBe(envelope)
  })

  it('offers human decisions for queued manual requests and leaves judging requests read-only', async () => {
    const pending = { ...request, input: {}, input_preview: '{}', input_masked: false, original_input: null }
    const view = mountCards({ queue: [pending, { ...pending, id: 'gate-2', phase: 'judging', summary_status: 'pending' }] })
    const manual = within(await view.findByRole('article', { name: request.id }))
    expect(manual.getByRole('button', { name: '이번만 승인' }).hasAttribute('disabled')).toBe(false)
    expect(manual.getByRole('textbox')).toBeTruthy()
    const judging = within(view.getByRole('article', { name: 'gate-2' }))
    expect(judging.queryByRole('button', { name: '이번만 승인' })).toBeNull()
    expect(judging.queryByRole('textbox')).toBeNull()
  })

  it('keeps a queued request actionable when the recent decision page is malformed', async () => {
    const view = mountCards({
      queue: [{ ...request, input: {}, input_preview: '{}', input_masked: false, original_input: null }],
      historyPage: { window_minutes: 'invalid', truncated: false, scan_exhausted: false },
    })
    const manual = within(await view.findByRole('article', { name: request.id }))
    expect(manual.getByRole('button', { name: '이번만 승인' }).hasAttribute('disabled')).toBe(false)
    expect((await view.findByRole('alert')).textContent).toContain('일부 기록 누락')
  })

  it('never approves a row with only a preview or no input', async () => {
    const view = mountCards({ queue: [request, { ...request, id: 'gate-2', input_preview: '{}' }] })
    await view.findByRole('alert')
    expect(view.getByRole('article', { name: request.id })).toBeTruthy()
    expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
  })

  it('keeps a queued model review and a read-only request out of the owner actions', async () => {
    const pending = { ...request, input: {}, input_preview: '{}', input_masked: false, original_input: null }
    const view = mountCards({ role: 'worker', personal: true, queue: [
      { ...pending, decision_route: 'KEEPER_REVIEW' },
      { ...pending, id: 'busy', waits_for_person: false, decision_route: 'KEEPER_REVIEW' },
      { ...pending, id: 'readable', decision_route: null },
      { ...pending, id: 'unknown', decision_route: 'FUTURE_REVIEW' },
      { ...pending, id: 'invalid', waits_for_person: 'true', decision_route: 'KEEPER_REVIEW' },
    ] })
    await view.findByRole('article', { name: request.id })
    expect(view.getByRole('article', { name: 'unknown' })).toBeTruthy()
    expect(view.queryByRole('article', { name: 'invalid' })).toBeNull()
    expect(view.getByRole('alert')).toBeTruthy()
    expect(view.getAllByRole('button', { name: '이번만 승인' })).toHaveLength(1)
    fireEvent.click(within(view.getByRole('article', { name: request.id })).getByRole('button', { name: '이번만 승인' }))
    await waitFor(() => expect(view.paths).toContain('/api/v1/keepers/patchbay-review'))
    expect(view.paths).not.toContain('/api/v1/dashboard/gate/resolve')
  })

  it.each(['admin', 'worker'] as const)('keeps %s personal reads and refreshes scoped to the account', async role => {
    const pending = { ...request, input: {}, input_preview: '{}', input_masked: false, original_input: null }
    const view = mountCards({ role, personal: true, queue: [pending, { ...pending, keeper_name: 'other', id: 'hidden' }] })
    await view.findByRole('article', { name: request.id })
    expect(view.queryByRole('article', { name: 'hidden' })).toBeNull()
    if (role === 'admin') {
      fireEvent.click(view.getByRole('button', { name: '이번만 승인' }))
      await view.findByRole('status')
    } else {
      expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
      const refresh = view.getByRole('button', { name: '다시 읽기' })
      await waitFor(() => expect(refresh.hasAttribute('disabled')).toBe(false))
      expect(view.queryByRole('alert')).toBeNull()
      fireEvent.click(refresh)
    }
    await waitFor(() => expect(view.paths).toContain('/api/v1/external-activity/mine/gate?force=1'))
    expect(view.paths).toContain('/api/v1/external-activity/mine/gate')
    expect(view.paths.map(path => path.split('?')[0])).not.toContain('/api/v1/dashboard/gate')
    expect(view.paths.map(path => path.split('?')[0])).not.toContain('/api/v1/external-activity/gate')
  })

  it('sends no decision reads for an empty Keeper roster', async () => {
    const view = mountCards({ owners: new Set(), personal: true })
    await waitFor(() => expect(view.getByRole('button').hasAttribute('disabled')).toBe(false))
    expect(view.paths).toEqual([])
  })

  it.each([
    { status: 403, code: 'tool_approval_reviewer_unauthorized', button: '거절', message: '권한이 없습니다' },
    { status: 503, code: 'tool_approval_review_pending', button: '이번만 승인', message: '잠시 후 다시' },
    { status: 503, code: 'server_booting', button: '이번만 승인', message: null },
    { status: 503, code: 'tool_approval_reviewer_unauthorized', button: '거절', message: '접수 여부' },
  ])('keeps the tool question actionable after $status $code', async ({ status, code, button, message }) => {
    const view = mountCards({ approvalError: { status, code }, approvals: [{
      id: 'tool:1', approvalId: 'a1', keeperName: 'studio', tool: 'write', toolCallId: 't1',
      args: '{}', question: 'Proceed?', because: '', askedAt: 700, timeoutSec: 60, viewerCanAnswer: true,
    }] })
    fireEvent.click(await view.findByRole('button', { name: button }))
    const feedback = await view.findByRole('status')
    if (message !== null) expect(feedback.textContent).toContain(message)
    await waitFor(() => expect(view.getByRole('button', { name: button }).hasAttribute('disabled')).toBe(false))
    expect(view.paths.filter(p => p === '/api/v1/keepers/tool-approval')).toHaveLength(1)
  })

  it('shows a readable tool call without offering a decision to a non-reviewer', async () => {
    const view = mountCards({ approvals: [{
      id: 'tool:1', approvalId: 'read-only', keeperName: 'studio', tool: 'write', toolCallId: 't1',
      args: '{}', question: 'Review me', because: '', askedAt: 700, timeoutSec: null, viewerCanAnswer: false,
    }] })
    const card = await view.findByRole('article', { name: 'read-only' })
    expect(card.textContent).toContain('권한이 없습니다')
    expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
    expect(view.queryByRole('button', { name: '거절' })).toBeNull()
    expect(view.paths).not.toContain('/api/v1/keepers/tool-approval')
  })

  it('distinguishes a tool decision without a waiting call and discloses recorded history coverage', async () => {
    const view = mountCards({ approvals: [{
      id: 'tool:1', approvalId: 'a1', keeperName: 'studio', tool: 'write', toolCallId: 't1',
      args: '{}', question: 'Proceed?', because: '', askedAt: 700, timeoutSec: 60, viewerCanAnswer: true,
    }] })
    fireEvent.click(await view.findByRole('button', { name: '이번만 승인' }))
    expect((await view.findByRole('status')).textContent).toContain('대기 중인 호출이 없어')
    expect(await view.findByText(/도구 결정 ·/)).toBeTruthy()
  })

  it('links an open AskUser to its own Inbox question', async () => {
    const askId = 'ask123'
    const view = mountCards({ asks: [{
      askId, keeperName: 'studio', viewerCanAnswer: true, context: null, taskId: null, goalId: null, askedAt: 400,
      questions: [{ questionId: 'q1', header: '의견', prompt: '의견을 남겨 주세요.', mode: 'SINGLE',
        freeText: { allowed: true, hint: null }, choices: [] }],
      resolution: { __typename: 'KeeperAskOpen', open: true },
    }] })
    expect((await view.findByRole('link', { name: '승인 · 질문' })).getAttribute('href')).toBe('#' + inboxItemPath('keeper_ask', askId, 'studio'))
  })
})
