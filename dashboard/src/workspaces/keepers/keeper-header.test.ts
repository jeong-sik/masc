// @vitest-environment jsdom
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { graphqlOperation } from '../../test-support/graphql-request'
import { keeperRosterRows } from '../../test-support/keeper-rows'
import { describe, expect, it, vi } from 'vitest'
import { isKeeperPathResting } from '../../api/keeper-diagnostics'
import { html } from '../../lib/html'
import { render, fireEvent, waitFor, within } from '@testing-library/react'
import { shellToasts } from '../../shell/shell-state'
import { formatContextDetail } from './keeper-roster-view'
import { APPROVAL_WORDS, toolApprovalModeOf } from './keeper-tool-approval-modes'
import { KeeperChatTab } from './keeper-chat-tab'
import { resolveCopy } from '../../lib/copy'
import { KEEPER_ACTION } from './keeper-action-words'
import { KeeperHeader } from './keeper-header'
import type { KeeperRosterItem } from './types'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the header of a Keeper', () => {
  setUpKeeperScreens()

  it('colors the Ctx pill of the header and the ring of the Chat tab by how full the context is, and leaves them plain with no reading', () => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ operations: [], messages: [], rows: [], keepers: [] })))
    const seen = (context_ratio: number | null) => {
      const keeper = makeRosterKeeper({ context_ratio, estimated_context_ratio: null, context_provenance: null })
      const header = render(
        html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
      )
      const pill = header.container.querySelector('[data-ctx="true"]')?.getAttribute('data-tone') ?? null
      header.unmount()
      const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
      const ring = chat.container.querySelector('.kp-ring-fill')?.getAttribute('data-tone') ?? null
      chat.unmount()
      return { pill, ring }
    }
    expect(seen(0.64)).toEqual({ pill: 'ok', ring: 'ok' })
    expect(seen(0.65)).toEqual({ pill: 'warn', ring: 'warn' })
    expect(seen(0.85)).toEqual({ pill: 'bad', ring: 'bad' })
    // The pill takes no color; the ring draws its empty track.
    expect(seen(null)).toEqual({ pill: null, ring: 'absent' })
  })

  it('offers to start a Keeper only when it is off', () => {
    const runningKeeper = makeRosterKeeper({ keepalive_running: true, status: 'running', phase: 'running', paused: false })
    const r1 = render(
      html`<${KeeperHeader} keeper=${runningKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r1.queryByRole('button', { name: '켜기' })).toBeNull()
    expect(r1.queryByRole('button', { name: '일시정지' })).not.toBeNull()
    // Idle booted keeper tucks Interrupt Turn and Delete into the ⋯ overflow menu
    expect(r1.queryByRole('button', { name: '현재 턴 중단' })).toBeNull()
    fireEvent.click(r1.getByTestId('keeper-actions-menu'))
    expect(r1.getByTestId('keeper-actions-popover').textContent).toContain('현재 턴 중단')
    expect(r1.getByTestId('keeper-actions-popover').textContent).toContain('삭제')
    r1.unmount()

    // A partial observation must never fall back to interrupting by name.
    const activeTurnKeeper = makeRosterKeeper({
      keepalive_running: true,
      status: 'running',
      phase: 'running',
      paused: false,
      active_turn: { lane: 'chat_operation', started_at_unix: 1_700_000_000 },
    })
    const rActive = render(
      html`<${KeeperHeader} keeper=${activeTurnKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect((rActive.getByRole('button', { name: '현재 턴 중단' }) as HTMLButtonElement).disabled).toBe(true)
    rActive.unmount()

    const pausedKeeper = makeRosterKeeper({ keepalive_running: false, status: 'paused', phase: 'paused', paused: true })
    const r2 = render(
      html`<${KeeperHeader} keeper=${pausedKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r2.queryByRole('button', { name: '켜기' })).toBeNull()
    expect(r2.queryByRole('button', { name: '재개' })).not.toBeNull()
    expect(r2.queryByRole('button', { name: '일시정지' })).toBeNull()
    r2.unmount()

    const unbootedKeeper = makeRosterKeeper({ keepalive_running: false, status: 'unbooted', phase: 'offline', paused: false })
    const r3 = render(
      html`<${KeeperHeader} keeper=${unbootedKeeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r3.queryByRole('button', { name: '켜기' })).not.toBeNull()
    expect(r3.queryByRole('button', { name: '일시정지' })).toBeNull()
    expect(r3.queryByRole('button', { name: '현재 턴 중단' })).toBeNull()
    fireEvent.click(r3.getByTestId('keeper-actions-menu'))
    expect(r3.getByTestId('keeper-actions-popover').textContent).not.toContain('현재 턴 중단')
    expect(r3.getByTestId('keeper-actions-popover').textContent).toContain('삭제')
    r3.unmount()
  })

  it.each([
    { phase: 'crashed', paused: false, action: 'start' },
    { phase: 'stopped', paused: false, action: 'start' },
    { phase: 'paused', paused: true, action: 'resume' },
    { phase: 'draining', paused: false, action: 'pause' },
    { phase: 'restarting', paused: false, action: 'pause' },
    { phase: 'draining', paused: true, action: null },
    { phase: 'restarting', paused: true, action: null },
  ] as const)('dispatches only the allowed lane action for $phase with paused=$paused', async ({ phase, paused, action }) => {
    // Health and status do not distinguish a stopped Keeper from one still draining.
    const keeper = makeRosterKeeper({ phase, paused, keepalive_running: false, status: 'offline', health: 'offline' })
    const writes: { path: string; body: unknown }[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/room')
      if (graphqlOperation(String(input), init) === 'KeeperToolApprovalModesQuery') {
        return Response.json({
          data: { keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null } },
        })
      }
      if (init?.method === 'POST') {
        const body = JSON.parse(String(init.body))
        writes.push({ path: String(input), body })
        const name = keeper.name
        if (action === 'start') return Response.json({ ok: true, action: 'boot', name, detail: 'started' })
        if (action === 'pause') return Response.json({ ok: true, action, name, committed: true, projection: phase })
        return Response.json({ ok: true, action, name, committed: true, projection: 'running',
          operation: 'resume_owner', commit_status: 'committed',
          receipt: { operation: 'resume_owner', keeper_name: name, operator_operation_id: body.operator_operation_id,
            expected_trace_id: 'tr', requested_at: 10 },
        })
      }
      return Response.json({})
    })
    const refreshed = vi.fn()
    const view = render(
      html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${refreshed} onDeleted=${vi.fn()} />`,
    )
    // Even when no action is offered, let the header's mount read finish.
    await waitFor(() => expect(toolApprovalModeOf(keeper.name)).toBe('auto'))
    expect(writes).toEqual([])
    expect(refreshed).not.toHaveBeenCalled()
    const actions = ['start', 'resume', 'pause'] as const
    const offered = actions.filter(kind => view.queryByRole('button', { name: resolveCopy(KEEPER_ACTION[kind]) }) !== null)
    expect(offered).toEqual(action === null ? [] : [action])
    if (action === null) return
    fireEvent.click(view.getByRole('button', { name: resolveCopy(KEEPER_ACTION[action]) }))
    await waitFor(() => expect(refreshed).toHaveBeenCalledTimes(1))
    expect(view.queryByRole('alert')).toBeNull()
    expect(shellToasts.peek().at(-1)?.tone).toBe(action === 'pause' ? 'info' : 'success')
    const path = `/api/v1/keepers/${encodeURIComponent(keeper.name)}`
    const expected_workspace = { base_path: '/room', masc_root: '/room/.masc' }
    if (action === 'start') expect(writes).toEqual([{ path: `${path}/boot`, body: { expected_workspace } }])
    else {
      const body = action === 'resume' ? { action, operator_operation_id: expect.any(String) } : { action }
      expect(writes).toEqual([{ path: `${path}/directive`, body: { ...body, expected_workspace } }])
    }
  })

  it('only interrupts the observed turn and distinguishes a signal, a changed turn and an incident', async () => {
    const token = '590a119d-e547-4d2a-b50a-1e6a0e1a3f05'
    const keeper = makeRosterKeeper({ active_turn: { lane: 'chat_operation', started_at_unix: 10, interrupt_token: token } })
    const received = { keeper_name: keeper.name, actor: 'operator', interrupt_token: token, chat_control_token: 'next' }
    const answers = [
      { ...received, signalled: false, reason: 'observed_turn_changed' },
      { ...received, signalled: false, reason: 'cancel_failed', detail: '중단 실패', error_code: 'interrupt_failed', incident_id: 'case-17' },
      { ...received, signalled: true, interrupt_token: 'other' },
      { ...received, signalled: true, keeper_name: 'another' },
      { ...received, signalled: true },
    ]
    const stops: unknown[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (!String(input).includes('/turn/interrupt')) return Response.json({})
      stops.push(JSON.parse(String(init?.body)))
      return Response.json(answers.shift())
    }))
    const refresh = vi.fn()
    const r = render(html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${refresh} onDeleted=${vi.fn()} />`)
    const stop = r.getByRole('button', { name: '현재 턴 중단' })
    for (const [index, notice] of ['턴이 바뀌어', 'case-17', '결과 미확인', '결과 미확인'].entries()) {
      fireEvent.click(stop)
      await waitFor(() => {
        expect(refresh).toHaveBeenCalledTimes(index + 1)
        expect(r.getByRole('alert').textContent).toContain(notice)
      })
    }
    fireEvent.click(stop)
    await waitFor(() => expect(refresh).toHaveBeenCalledTimes(5))
    expect(stops).toEqual(Array.from({ length: 5 }, () => ({ name: keeper.name, interrupt_token: token })))
    expect(r.queryByRole('alert')).toBeNull()
    expect(shellToasts.peek().at(-1)?.tone).toBe('info')
    expect(shellToasts.peek().some((toast) => toast.tone === 'success')).toBe(false)
  })

  it('does not credit an empty response with a completed boot or repeat the POST', async () => {
    const keeper = makeRosterKeeper({ phase: 'offline', paused: false, keepalive_running: false })
    const writes = vi.fn()
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/room')
      if (String(input).endsWith('/boot') && init?.method === 'POST') writes(JSON.parse(String(init.body)))
      return Response.json({})
    })
    const refresh = vi.fn()
    const view = render(html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${refresh} onDeleted=${vi.fn()} />`)
    fireEvent.click(view.getByRole('button', { name: '켜기' }))
    await waitFor(() => expect(view.getByRole('alert').textContent).toContain('결과 미확인'))
    expect(refresh).toHaveBeenCalledOnce()
    expect(writes).toHaveBeenCalledOnce()
    expect(writes).toHaveBeenCalledWith({ expected_workspace: { base_path: '/room', masc_root: '/room/.masc' } })
    expect(shellToasts.peek().some((toast) => toast.tone === 'success')).toBe(false)
  })

  it('shows green only for a Keeper known to be well', () => {
    const chip = (overrides: Partial<KeeperRosterItem>) => {
      const r = render(
        html`<${KeeperHeader} keeper=${makeRosterKeeper(overrides)} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
      )
      const pill = r.container.querySelector('.kp-pill-row .kp-pill')!
      const read = [pill.textContent?.trim(), pill.getAttribute('data-tone')]
      r.unmount()
      return read
    }
    expect(chip({ health: 'healthy' })).toEqual(['정상', 'ok'])
    expect(chip({ health: 'offline' })).toEqual(['오프라인', 'default'])
    expect(chip({ health: 'unknown' })).toEqual(['알 수 없음', 'default'])
    expect(chip({ health: 'unknown', declaration: { requirements: ['runtime_check_required'] } })).toEqual(['시작 안 함', 'default'])
  })

  it('says how the Keeper works in its status and leaves the change to its settings', async () => {
    const keeper = makeRosterKeeper({ activation_mode: 'on_demand' })
    const r = render(
      html`<${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(r.getByRole('group', { name: 'Keeper 켜고 끄기' }).querySelector('select')).toBeNull()
    fireEvent.click(r.getByRole('button', { name: /상태/ }))
    const row = await r.findByTestId('keeper-activation-mode')
    expect(row.textContent).toContain('부르면 답하기')
    expect(row.querySelector('a')?.getAttribute('href')).toBe(`#/keepers/${keeper.name}/config`)
    r.unmount()

    // The roster row of a Keeper that never started does not carry the mode, so nothing is said.
    const unread = render(
      html`<${KeeperHeader} keeper=${makeRosterKeeper({ activation_mode: null })} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    fireEvent.click(unread.getByRole('button', { name: /상태/ }))
    await unread.findByTestId('keeper-status-says')
    expect(unread.queryByTestId('keeper-activation-mode')).toBeNull()
    unread.unmount()
  })

  it('decodes live numeric release_at, terminal candidate failures, waiting_heads, and KeeperHeader diagnostic banner', () => {
    const items = keeperRosterRows([
      {
        name: 'e-masc-the-leader',
        ownership: { kind: 'operator' },
        status: 'active',
        phase: 'running',
        health: 'failing',
        paused: false,
        keepalive_running: true,
        activation_mode: 'autonomous',
        runtime_id: 'ollama-deepseek-then-glm',
        context_ratio: null,
        context_provenance: 'estimated',
        estimated_context_ratio: 0.61,
        context_metrics_unavailable_reason: 'usage_scope_unavailable',
        attention: { state: 'retrying' },
        runtime_blocker_summary: 'Connection reset on glm-5.3-flash',
        runtime_blocker_signature: 'net:eof',
        runtime_path_rest: {
          status: 'resting',
          runtime_id: 'glm-coding.glm-5.3-flash',
          release_at: 1_764_036_000,
          release_basis: 'rate_limit',
        },
        operator_disposition: 'retry_later',
        operator_disposition_reason: 'transient_runtime_retry',
        failing_since: 1_700_000_000,
        next_action: 'probe',
        last_failure: { cause: 'provider', at_unix: 1_700_000_050 },
        runtime_lane_observation: {
          evidence: {
            failures: [
              {
                runtime_id: 'ollama_cloud.deepseek',
                summary: 'session limit reached',
                api_candidate_fault: { kind: 'binding', fact: 'rate_limit' },
              },
            ],
            terminal: {
              kind: 'candidate',
              runtime_id: 'glm-coding.glm-5.3-flash',
              attempt: 2,
              summary: 'connection reset by peer',
            },
          },
        },
        recent_turns: {
          known_since: 1_700_000_000,
          slots: [{ starts_at: 1_700_001_000, ok: 2, rested: 1, failed: 4, scheduled: 3, reacted: 2, chat: 1, own: 1, unknown: 0 }],
        },
      },
      {
        name: 'paused-resting-keeper',
        status: 'paused',
        phase: 'paused',
        health: 'healthy',
        attention: { state: 'clear' },
        paused: true,
        keepalive_running: false,
        activation_mode: 'autonomous',
        runtime_id: 'glm-coding.glm-5.3-flash',
        runtime_path_rest: {
          status: 'resting',
          runtime_id: 'glm-coding.glm-5.3-flash',
          release_at: 1_764_036_000,
          release_basis: 'rate_limit',
        },
      },
    ])

    expect(items).toHaveLength(2)
    const k = items[0]!
    const pausedK = items[1]!
    expect(isKeeperPathResting(k)).toBe(true)
    expect(isKeeperPathResting(pausedK)).toBe(false)
    expect(k.runtime_path_rest?.release_at).toContain('2025-11-25')
    expect(k.turns_24h_breakdown).toEqual({ ok: 2, rested: 1, failed: 4, causes: { scheduled: 3, reacted: 2, chat: 1, own: 1, unknown: 0 } })
    expect(k.runtime_lane_failures).toHaveLength(2)
    expect(formatContextDetail(k).label).toBe('~61%')

    const hdr = render(
      html`<${KeeperHeader}
        keeper=${k}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    fireEvent.click(hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    expect(hdr.container.textContent).toContain('Connection reset on glm-5.3-flash')
    expect(hdr.container.textContent).toContain('ollama_cloud.deepseek')
    expect(hdr.container.textContent).toContain('connection reset by peer')
    expect(hdr.container.textContent).toContain('retry_later')
    expect(hdr.container.textContent).toContain('성공 2 · 휴식 1 · 실패 4')
    expect(hdr.container.textContent).toContain('~61%')
    hdr.unmount()
  })

  it('says in the status that this Keeper never asks and that the saved modes could not be read', async () => {
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'KeeperToolApprovalModesQuery') {
        return json({
          data: {
            keeperToolApprovalModes: {
              defaultMode: 'AUTO',
              overrides: [{ keeper: 'code-reviewer-sister', mode: 'YOLO' }],
              restoreError: 'corrupt tool-approval-modes.json line 2',
            },
          },
        })
      }
      return json({})
    })

    const hdr = render(
      html`<${KeeperHeader}
        keeper=${makeRosterKeeper()}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    fireEvent.click(hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    await waitFor(() => {
      const status = hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' })
      expect(status.textContent).toContain('⚠ 묻지 않음')
      expect(status.title).toContain(APPROVAL_WORDS.yolo)
      expect(status.title).toContain('승인 모드 복구 오류')
      expect(hdr.container.textContent).toContain('corrupt tool-approval-modes.json line 2')
    })
  })

  it('keeps the codes of a healthy disposition in the closed diagnosis', () => {
    // A healthy pass disposition asks nothing of a person, and its codes stay in the closed debug fold.
    const healthyKeeper = {
      ...makeRosterKeeper(),
      name: 'healthy-keeper',
      phase: 'running',
      operator_disposition: 'pass',
      operator_disposition_reason: 'healthy',
    }
    vi.stubGlobal('fetch', async () => Response.json({ default: 'auto', overrides: [], restore_error: null }))
    const cleanHdr = render(
      html`<${KeeperHeader}
        keeper=${healthyKeeper}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    const cleanTrigger = cleanHdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' })
    expect(cleanTrigger.textContent).toBe('상태 ▾')
    fireEvent.click(cleanTrigger)
    expect(cleanHdr.getByTestId('keeper-status-says').textContent).toBe('켜져 있고 다음 일을 기다립니다.')
    expect(cleanHdr.queryByTestId('keeper-status-next')).toBeNull()
    const fold = cleanHdr.getByRole('region', { name: 'Keeper 런타임 진단' }).closest('details')
    expect(fold?.open).toBe(false)
    expect(fold?.textContent).toContain('disposition=pass')
  })

  it('keeps runtime diagnostics in the status popover until opened and closes them when switching Keepers', () => {
    const header = (keeper: KeeperRosterItem) => html`
      <${KeeperHeader} keeper=${keeper} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />
    `
    const blocked = makeRosterKeeper({
      health: 'failing', phase: 'running',
      attention: { state: 'blocked', summary: 'provider 429' }, runtime_blocker_summary: 'provider 429',
    })
    const view = render(header(blocked))
    const trigger = () => view.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' })
    expect(trigger().getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByText('provider 429', { exact: false })).toBeNull()
    fireEvent.click(trigger())
    const diagnostics = () => within(view.getByRole('dialog')).getByRole('region', { name: 'Keeper 런타임 진단' })
    expect(diagnostics().textContent).toContain('provider 429')
    fireEvent.keyDown(trigger(), { key: 'Escape' })

    const history = makeRosterKeeper({
      turns_24h_breakdown: { ok: 10, rested: 1, failed: 2, causes: { scheduled: 1, reacted: 0, chat: 1, own: 0, unknown: 0 } },
    })
    view.rerender(header(history))
    expect(view.queryByRole('dialog')).toBeNull()
    fireEvent.click(trigger())
    expect(diagnostics().textContent).toContain('성공 10 · 휴식 1 · 실패 2')
    view.rerender(header({ ...blocked, name: 'another-keeper' }))
    expect(trigger().getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('dialog')).toBeNull()
  })
})
