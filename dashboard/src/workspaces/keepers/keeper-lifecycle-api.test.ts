// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from 'vitest'
import * as shellPaths from '../../api/dashboard-shell-paths'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { shellToasts } from '../../shell/shell-state'
import { KeeperDebugCompanion } from './keeper-debug-companion'
import { KeeperHeader } from './keeper-header'
import {
  interruptKeeperTurnAction,
  pauseKeeperAction,
  resumeKeeperAction,
  shutdownKeeperAction,
} from './keeper-lifecycle-api'
import { decodeKeeperReceipt } from './keeper-lifecycle-receipt'
import { makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

const resume = (id: string) => ({
  ok: true, name: 'alpha', action: 'resume', operation: 'resume_owner',
  committed: true, commit_status: 'already_committed', projection: 'running',
  receipt: { operation: 'resume_owner', keeper_name: 'alpha', expected_trace_id: 'trace',
    requested_at: 102, operator_operation_id: id },
})

const partial = (id: string) => ({
  ...resume(id), ok: false, projection: 'committed_followup_failed', error: 'lane offline',
})

const history = {
  name: 'alpha', reason: 'operator_debug_companion_clear', official_client_session_cleared: true,
  preserve_system_prompt: false, cleared_message_count: 3, checkpoint_found: true, writers_kept: [],
}

describe('Keeper control receipts', () => {
  setUpKeeperScreens()
  beforeEach(() => {
    vi.spyOn(shellPaths, 'fetchDashboardShellPaths').mockResolvedValue({
      ok: true, value: { effective_base_path: '/room', effective_masc_root: '/room/.masc' },
    })
  })

  it('pins a lost resume through remount and clears only after the committed 202, without booting', async () => {
    const keeper = makeRosterKeeper({ name: 'alpha', phase: 'paused', paused: true })
    const refresh = vi.fn()
    const show = () => render(html`<${KeeperHeader} keeper=${keeper} activeTab="chat"
      onSelectTab=${vi.fn()} onLifecycleMutated=${refresh} onDeleted=${vi.fn()} />`)
    const requests: string[] = []
    const paths: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      if (!String(input).includes('/api/v1/keepers/') || init?.method !== 'POST') return Response.json({})
      const id = JSON.parse(String(init.body)).operator_operation_id
      requests.push(id)
      paths.push(String(input))
      if (requests.length === 1) return Response.json(partial('other'), { status: 202 })
      if (requests.length === 2) return Response.json(partial(id), { status: 202 })
      return Response.json(resume(id))
    })
    const first = show()
    fireEvent.click(first.getByRole('button', { name: '재개' }))
    await waitFor(() => expect(first.getByRole('alert').textContent).toContain('결과 미확인'))
    first.unmount()
    const next = show()
    fireEvent.click(next.getByRole('button', { name: '재개' }))
    await waitFor(() => expect(next.getByRole('alert').textContent).toContain('lane offline'))
    expect(requests[0]).toBeTruthy()
    expect(requests[1]).toBe(requests[0])
    expect(refresh).toHaveBeenCalledTimes(2)
    expect(shellToasts.peek().some(t => t.tone === 'success')).toBe(false)
    fireEvent.click(next.getByRole('button', { name: '재개' }))
    await waitFor(() => expect(refresh).toHaveBeenCalledTimes(3))
    expect(requests[2]).not.toBe(requests[0])
    expect(paths).toEqual(Array(3).fill('/api/v1/keepers/alpha/directive'))
    expect(shellToasts.peek().at(-1)?.tone).toBe('success')
  })

  it('does not retire a later request when an older pause finally returns, and isolates sessions', async () => {
    let finish!: (response: Response) => void
    const slow = new Promise<Response>(done => { finish = done })
    const seen: string[] = []
    vi.stubGlobal('fetch', async (_input: RequestInfo | URL, init?: RequestInit) => {
      const body = JSON.parse(String(init?.body))
      if (body.action === 'pause') return slow
      seen.push(body.operator_operation_id)
      return Response.json({ ok: true })
    })
    const older = pauseKeeperAction('alpha')
    await resumeKeeperAction('alpha')
    finish(Response.json({ ok: true, name: 'alpha', action: 'pause', committed: true, projection: 'paused' }))
    expect((await older).ok).toBe(true)
    await resumeKeeperAction('alpha')
    bumpSessionEpoch()
    await resumeKeeperAction('alpha')
    expect(seen).toHaveLength(3)
    expect(seen[0]).toBe(seen[1])
    expect(seen[1]).not.toBe(seen[2])
  })

  it('reports submitted, already pending or already absent without claiming the Keeper stopped', async () => {
    const base = { name: 'alpha', action: 'shutdown', ok: true }
    const responses = [
      { ...base, shutdown_status: 'submitted', operation_id: 'shutdown-7' },
      { ...base, shutdown_status: 'already_pending', operation_id: 'shutdown-7' },
      { ...base, already_absent: true },
    ]
    vi.stubGlobal('fetch', async () => Response.json(responses.shift()))
    expect(await shutdownKeeperAction('alpha')).toMatchObject({ ok: true, value: { kind: 'submitted', operation: 'shutdown-7' } })
    expect(await shutdownKeeperAction('alpha')).toMatchObject({ ok: true, value: { kind: 'already_pending', operation: 'shutdown-7' } })
    expect(await shutdownKeeperAction('alpha')).toMatchObject({ ok: true, value: { kind: 'already_absent' } })
  })

  it('fails closed for contradictory replies, missing identities and unknown phases', () => {
    const boot = { name: 'alpha', action: 'boot', ok: true, already_live: true, signalled: true }
    const shutdown = { name: 'alpha', action: 'shutdown', ok: true }
    const pause = { name: 'alpha', action: 'pause', ok: true, committed: true, projection: 'paused' }
    const command = { action: 'resume', operation: 'r-1' } as const
    const valid = resume('r-1')
    for (const body of [null, {}, { ...boot, name: 'beta' }, { ...boot, action: 'reset' },
      { ...boot, signalled: false }, { ...boot, error: 'failed' }, { ...boot, committed: true }]) {
      expect(() => decodeKeeperReceipt(body, 200, 'alpha', { action: 'boot' })).toThrow()
    }
    for (const body of [shutdown, { ...shutdown, shutdown_status: 'submitted' },
      { ...shutdown, operation_id: 'x', already_absent: true }, { ...shutdown, operation_id: 'x', shutdown_status: 'completed' }]) {
      expect(() => decodeKeeperReceipt(body, 200, 'alpha', { action: 'shutdown' })).toThrow()
    }
    for (const projection of ['running', 'unknown']) {
      expect(() => decodeKeeperReceipt({ ...pause, projection }, 200, 'alpha', { action: 'pause' })).toThrow()
    }
    for (const body of [resume('r-2'), { ...valid, committed: false }, { ...valid, projection: 'paused' },
      { ...valid, receipt: { ...valid.receipt, keeper_name: 'wrong' } }, { ...valid, receipt: null }, partial('r-1')]) {
      expect(() => decodeKeeperReceipt(body, 200, 'alpha', command)).toThrow()
    }
    expect(() => decodeKeeperReceipt(valid, 202, 'alpha', command)).toThrow()
    expect(decodeKeeperReceipt(boot, 200, 'alpha', { action: 'boot' }).kind).toBe('already_live')
    expect(decodeKeeperReceipt({ ...pause, projection: 'unregistered' }, 200, 'alpha', { action: 'pause' }))
      .toEqual({ kind: 'pause', phase: 'unregistered' })
  })

  it('never falls back to stopping by name', async () => {
    const send = vi.fn()
    vi.stubGlobal('fetch', send)
    expect((await interruptKeeperTurnAction('alpha', '')).ok).toBe(false)
    expect((await interruptKeeperTurnAction('alpha', 'stale')).ok).toBe(false)
    expect(send).not.toHaveBeenCalled()
  })

  it('rejects incomplete clear results and distinguishes removal of an unreadable checkpoint', () => {
    const clear = (detail: unknown) => decodeKeeperReceipt({ action: 'clear', name: 'alpha', ok: true, detail },
      200, 'alpha', { action: 'clear', reason: history.reason })
    for (const detail of ['cleared', {}, null, { ...history, name: 'beta' }, { ...history, reason: 'other' },
      { ...history, official_client_session_cleared: false }, { ...history, preserve_system_prompt: true },
      { ...history, checkpoint_found: false }, { ...history, cleared_message_count: -1 }]) {
      expect(() => clear(detail)).toThrow()
    }
    expect(clear({ name: 'alpha', reason: history.reason, official_client_session_cleared: true,
      checkpoint_found: true, writers_kept: [],
      undecodable_checkpoint_removed: { checkpoint_path: 'checkpoint', decode_error: 'corrupt' },
    })).toEqual({ kind: 'unreadable_checkpoint_removed' })
  })

  it.each([
    [400, 'proven_pre_effect', 'alpha', /거절.*failed/, 0, undefined],
    [400, 'proven_pre_effect', 'other', /결과 미확인/, 1, undefined],
    [400, 'proven_pre_effect', 'alpha', /결과 미확인/, 1, 'restore_session_record'],
    [500, 'proven_post_effect', 'alpha', /재시도로 복구되지 않습니다.*백업/, 1, 'restore_session_record'],
    [500, 'proven_post_effect', 'alpha', /일시 정지 상태를 저장하지 못했습니다/, 1, 'check_paused_state'],
    [400, undefined, 'alpha', /결과 미확인/, 1, undefined],
    [500, 'proven_post_effect', 'alpha', /메시지를 삭제했지만/, 1, undefined],
    [500, 'effect_outcome_unknown', 'alpha', /공식 클라이언트 세션을 삭제/, 1, undefined],
    [500, 'proven_post_effect', 'other', /결과 미확인/, 1, undefined],
  ] as const)('refreshes after possible clear effects, without retrying (%s %s %s)', async (status, disposition, name, notice, count, recovery) => {
    const write = vi.fn()
    const refresh = vi.fn()
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      if (!String(input).endsWith('/clear')) return Response.json({}, { status: 404 })
      write()
      const detail = disposition === 'proven_pre_effect' ? { name, recovery } : { name, official_client_session_cleared: true, recovery }
      return Response.json({ ok: false, name: 'alpha', action: 'clear', effect_disposition: disposition, error: 'failed', detail }, { status })
    })
    const view = render(html`<${KeeperDebugCompanion} keeperName="alpha" ownership=${{ kind: 'operator' }}
      focusTurn=${{ turnRef: 'trace#1', tab: 'context', seq: 1 }} onMutated=${refresh}
      onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    fireEvent.click(await view.findByRole('button', { name: 'Clear Context…' }))
    fireEvent.click(await view.findByRole('button', { name: 'Clear Context 실행 확인' }))
    await view.findByText(notice)
    expect(refresh).toHaveBeenCalledTimes(count)
    expect(write).toHaveBeenCalledTimes(1)
  })

  it.each(['clear', 'reset'] as const)('keeps %s unconfirmed until the intended Keeper answers', async action => {
    const requests: string[] = []
    const refresh = vi.fn()
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      if (!String(input).endsWith(`/${action}`)) return Response.json({}, { status: 404 })
      requests.push(String(input))
      return Response.json({ ok: true, action, name: requests.length === 1 ? 'beta' : 'alpha', detail: action === 'clear' ? history : 'applied' })
    })
    const view = render(html`<${KeeperDebugCompanion} keeperName="alpha" ownership=${{ kind: 'operator' }}
      focusTurn=${{ turnRef: 'trace#1', tab: 'context', seq: 1 }} onMutated=${refresh}
      onClose=${vi.fn()} onInspect=${vi.fn()} />`)
    const submit = async () => {
      const verb = action === 'clear' ? 'Clear Context' : 'Reset Keeper'
      fireEvent.click(await view.findByRole('button', { name: verb + '…' }))
      fireEvent.click(await view.findByRole('button', { name: verb + ' 실행 확인' }))
    }
    await submit()
    await view.findByText(/결과 미확인/)
    expect(requests).toHaveLength(1)
    expect(refresh).toHaveBeenCalledOnce()
    await submit()
    await view.findByText(action === 'clear' ? '컨텍스트가 초기화되었습니다.' : 'Keeper 리셋이 완료되었습니다.')
    expect(requests).toHaveLength(2)
    expect(refresh).toHaveBeenCalledTimes(2)
  })
})
