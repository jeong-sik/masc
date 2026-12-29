// A row action from the list the server sends to the request it takes, through the Add-ons tab.

import { webcrypto } from 'node:crypto'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'

const text = { type: 'string', minLength: 1 }
const rack = {
  configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
  instances: [{
    instance_id: 'quiz-1', addon_id: 'operator-quiz', title: 'Operator quiz', revision: 'a'.repeat(64), incarnation: 'n1',
    run_id: 'run', runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1,
    action_schema: { type: 'object', properties: { action: { type: 'object', oneOf: [{
      type: 'object', additionalProperties: false, required: ['kind', 'ask_id', 'question_id', 'note'],
      properties: { kind: { type: 'string', const: 'dispute' }, ask_id: text, question_id: text, note: text },
    }] } } },
    package: { presentation: { description: null, readings: [], actions: [{
      lane_id: 'quiz/questions', label: 'Dispute this grade', fixed: { kind: 'dispute' },
      from_row: { ask_id: ['dispute', 'ask_id'], question_id: ['dispute', 'question_id'] },
    }] } },
    row_actions: [{ index: 0, offered: { branch: 0, human: [{ name: 'note', required: true }] } }],
  }],
  rows: [{
    id: 'r1', lane_id: 'quiz-1/quiz/questions', kind: 'event', title: 'Answered', observed_at: 1, subject_id: 's/q-1',
    clock: null, actor: null, fields: { dispute: { ask_id: 'ask-1', question_id: 'q-1' } }, evidence: [], related_ids: [],
  }],
  coverage: [],
}

describe('a row action in the Add-ons tab', () => {
  const originalFetch = globalThis.fetch
  const listeners = new Set<observer.ObserverListener>()

  beforeEach(() => {
    resetAuthStateForTests()
    vi.stubGlobal('crypto', webcrypto)
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
  })

  afterEach(() => {
    cleanup()
    sessionStorage.clear()
    bumpSessionEpoch()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    listeners.clear()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  it.each([false, true])('keeps the form through a failed refresh and handles a lost reply (%s)', async (loseReply) => {
    let failing = false
    let failedReads = 0
    const sent: { instance_id: string; request_id: string; expected_incarnation: string; action: unknown }[] = []
    const checked: string[][] = []
    const json = (body: unknown, status = 200) =>
      new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        if (failing) failedReads += 1
        return failing ? json({ error: 'unavailable' }, 503) : json(laneAddonsRelayData(rack))
      }
      if (url.startsWith('/api/v1/lane-addons/actions')) {
        if (init?.method === 'POST') {
          sent.push(JSON.parse(String(init.body)))
          if (loseReply) throw new TypeError('connection lost after accepting the action')
        } else {
          const params = new URL(url, 'https://example.test').searchParams
          checked.push([params.get('instance_id')!, params.get('request_id')!])
        }
        const first = sent[0]!
        const receipt = { ...first, incarnation: first.expected_incarnation, state: 'confirmed', result: { dispute: 'received' } }
        if (checked.length === 1) return json({ ...receipt, incarnation: 'other-worker' })
        return json(receipt)
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return json({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      return json({})
    }) as typeof fetch
    const onInspect = vi.fn()
    render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${onInspect} />`)

    const list = await screen.findByTestId('addon-row-actions', undefined, { timeout: 5000 })
    fireEvent.click(list.querySelector('li button')!)
    const dialog = screen.getByRole('dialog')
    const note = dialog.querySelector<HTMLInputElement>('[name="note"]')!
    const send = dialog.querySelector<HTMLButtonElement>('.btn-primary')!
    fireEvent.input(note, { target: { value: 'typed' } })

    // What one commit does: the cache drops the list, and the tab reads it again.
    const refresh = async () => {
      const data = { type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: 'quiz-1' }
      await act(async () => {
        resourceCache.invalidateTopic('lane_addon')
        for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
      })
    }
    failing = true
    await refresh()
    await waitFor(() => expect(failedReads).toBeGreaterThan(0), { timeout: 5000 })
    await waitFor(() => expect(send.disabled).toBe(true), { timeout: 5000 })
    failing = false
    await refresh()
    await waitFor(() => expect(send.disabled).toBe(false), { timeout: 5000 })
    expect(note.isConnected && note.value).toBe('typed')

    fireEvent.click(send)
    if (loseReply) {
      await waitFor(() => expect(sent).toHaveLength(1))
      await waitFor(() => expect(send.disabled).toBe(false))
      expect(note.isConnected && note.value).toBe('typed')
      expect(JSON.stringify(sessionStorage)).not.toContain('typed')
      expect(JSON.stringify(sessionStorage)).toContain(sent[0]!.request_id)
      fireEvent.click(send)
      await waitFor(() => expect(checked).toHaveLength(1))
      await waitFor(() => expect(send.disabled).toBe(false))
      expect(note.isConnected && note.value).toBe('typed')
      // The transport session restarts. Only coordinates and a digest survived.
      cleanup()
      bumpSessionEpoch()
      resourceCache.clearAll()
      render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${onInspect} />`)
      const check = await screen.findByRole('button', { name: '결과 조회' }, { timeout: 5000 })
      fireEvent.click(check)
      await waitFor(() => expect(checked).toHaveLength(2))
      await waitFor(() => expect(JSON.stringify(sessionStorage)).not.toContain(sent[0]!.request_id))
      expect(checked).toEqual([['quiz-1', sent[0]!.request_id], ['quiz-1', sent[0]!.request_id]])
    }
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(sent).toEqual([{
      instance_id: 'quiz-1', expected_incarnation: 'n1', request_id: expect.any(String),
      action: { kind: 'dispute', ask_id: 'ask-1', question_id: 'q-1', note: 'typed' },
    }])
    expect(onInspect).not.toHaveBeenCalled()
    fireEvent.click(await screen.findByRole('button', { name: '영수증 보기' }))
    expect(onInspect).toHaveBeenCalledWith(expect.objectContaining({
      subtitle: sent[0]!.request_id,
      data: expect.objectContaining({ result: { dispute: 'received' } }),
    }))
  })
})
