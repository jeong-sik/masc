// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { navigate, resetRouterForTests, resolveRoute } from '../../routes/router'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationDetailData,
  gqlScheduledAutomationPageData,
} from '../../test-support/gate-graphql'
import { routed } from '../../test-support/routed-screen'
import { scheduleCancelFailure } from './schedule-cancel-failure'
import { SchedulesTab } from './schedules-tab'

function response(withdrawal: unknown, scheduleId = 'schedule-one'): ApiError {
  return {
    kind: 'validation', status: 400, code: null, retryable: false, message: 'server refusal',
    body: {
      ok: false, message: 'server refusal',
      data: { status: 'error', schedule_id: scheduleId, error_kind: 'queued_wake_withdrawal_failed', withdrawal },
    },
  }
}

describe('schedule cancellation failure', () => {
  it('retains a legacy or incompatible refusal message', () => {
    const mismatch = response({ stage: 'discover', reason: 'withdrawal_failed', keeper_name: 'wrong' })
    const foreign = response({ stage: 'withdraw', reason: 'withdrawal_failed', keeper_name: 'wrong' }, 'schedule-two')
    expect(scheduleCancelFailure(mismatch, 'schedule-one')).toBe('server refusal')
    expect(scheduleCancelFailure(foreign, 'schedule-one')).toBe('server refusal')
    expect(scheduleCancelFailure({ ...mismatch, body: undefined }, 'schedule-one')).toBe('server refusal')
  })
})

describe('SchedulesTab sessionEpoch busy reset', () => {
  const linked = {
    schedule_id: 'agenda',
    schedule_instance_id: 'expected',
    status: 'scheduled',
    payload_summary: 'Meeting',
    payload_keeper_name: 'desk',
    payload_target: 'keeper:desk',
    payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'desk', message: 'Review the ledger.', title: 'Meeting' } },
  }
  const link = scheduleHistoryRoute('desk', {
    scheduleId: linked.schedule_id,
    scheduleInstanceId: linked.schedule_instance_id,
  })

  let writes: Record<string, unknown>[]
  let resolveWrite!: (reply: Response) => void

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resourceCache.clearAll()
    writes = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'ScheduledAutomationPageQuery') {
        return Response.json({
          data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(linked)], {
            activeOnlySelector: Boolean(gql.vars.activeOnly),
            payloadTargetSelector: typeof gql.vars.payloadTarget === 'string' ? gql.vars.payloadTarget : null,
            requestCount: 1,
            nextCursor: null,
            truncated: false,
          }),
        })
      }
      if (gql?.op === 'ScheduledAutomationDetailQuery') {
        return Response.json({
          data: gqlScheduledAutomationDetailData(gqlScheduleRequestFromRest(linked), []),
        })
      }
      if (init?.method === 'POST') {
        writes.push(JSON.parse(String(init.body)))
        return new Promise<Response>((resolve) => { resolveWrite = resolve })
      }
      return Response.json({})
    }))
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  it('clears busyAction immediately when sessionEpoch advances during a pending schedule write', async () => {
    resetRouterForTests(link)
    const route = resolveRoute(link)
    const view = render(routed(SchedulesTab, {
      subroute: route.subroute,
      entityId: route.entityId,
      onNavigate: navigate,
      onInspect: vi.fn(),
    }))

    const editButton = await view.findByRole('button', { name: '수정' }) as HTMLButtonElement
    await waitFor(() => expect(editButton.disabled).toBe(false))
    fireEvent.click(editButton)
    const dialog = await view.findByRole('dialog')
    fireEvent.submit(dialog.querySelector('form')!)
    await waitFor(() => expect(writes).toHaveLength(1))
    expect(editButton.disabled).toBe(true)

    // Advancing sessionEpoch while the old write is still unresolved immediately clears busyAction.
    act(() => { bumpSessionEpoch() })
    await waitFor(() => expect(view.queryByRole('dialog')).toBeNull())
    await waitFor(() => {
      expect((view.getByRole('button', { name: '수정' }) as HTMLButtonElement).disabled).toBe(false)
    })
    expect((view.getByRole('button', { name: '예약 취소' }) as HTMLButtonElement).disabled).toBe(false)

    // Settling the superseded write afterwards does not re-disable buttons or disturb the new epoch.
    await act(async () => {
      resolveWrite(Response.json({ ok: true, data: { schedule_id: linked.schedule_id, schedule_instance_id: 'stale' } }))
      await Promise.resolve()
    })
    expect((view.getByRole('button', { name: '수정' }) as HTMLButtonElement).disabled).toBe(false)
  })
})
