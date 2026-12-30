// @vitest-environment jsdom
import { fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { KeeperChatTab } from './keeper-chat-tab'
import { makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

const input = {
  id: 'input', role: 'tool', ts: 1, tool_call_name: 'masc_keeper_delegate', turn_ref: 'trace#1',
  delivery_key: { kind: 'operation', operation_id: 'waiting' },
  transcript_slot: { kind: 'tool_delivery', ordinal: 0 },
  content: JSON.stringify({ target: 'reviewer', state: 'Succeeded', status: 'ok' }),
}

function conversation(row: object, result: object) {
  const requested: (string | null)[] = []
  vi.stubGlobal('fetch', vi.fn(async (resource: RequestInfo | URL) => {
    const url = new URL(String(resource), 'https://example.test')
    if (url.pathname.endsWith('/chat/history/page')) {
      return Response.json({ messages: [row], has_more: false, next_cursor: null })
    }
    if (url.pathname.endsWith('/chat/operations')) return Response.json(queuedOperations())
    if (url.pathname.endsWith('/tool-result')) {
      requested.push(url.searchParams.get('execution_id'))
      return Response.json(result)
    }
    return Response.json({ rows: [] })
  }))
  const view = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper({ name: 'alpha' })}
    onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
  return { view, requested }
}

describe('what the original tool card can confirm', () => {
  setUpKeeperScreens()
  afterEach(() => vi.unstubAllGlobals())

  it('never treats a desired state in the arguments as execution or a result address', async () => {
    const { view, requested } = conversation(input, {})
    const card = await view.findByTestId('chat-delegate-card')
    const summary = card.querySelector('summary')!
    expect(summary.textContent).toContain('실행 미확인')
    expect(summary.textContent).not.toContain('Succeeded')
    fireEvent.click(summary)
    await waitFor(() => expect(card.querySelector('details')?.open).toBe(true))
    expect(requested).toEqual([])
  })

  it('can show a stored result without inferring success', async () => {
    const { view, requested } = conversation({
      ...input, tool_call_name: 'Read', tool_input: { path: 'example' }, tool_output: 'saved',
    }, {})
    const card = await view.findByTestId('chat-tool-card')
    expect(card.querySelector('summary')?.textContent).toContain('결과 기록')
    expect(requested).toEqual([])
  })

  it.each([
    ['original', 'Queued'],
    ['different', '결과 미확인'],
  ])('updates a recorded call only with its own result (%s)', async (executionId, label) => {
    const { view, requested } = conversation({
      ...input, id: 'tool', execution_id: 'original',
      transcript_slot: { kind: 'tool_call', execution_id: 'original', ordinal: 0 },
    }, {
      state: 'page', keeper: 'alpha', execution_id: executionId, is_error: false,
      page: { offset: 0, eof: true, content: JSON.stringify({ state: 'Queued', operation_id: 'accepted' }) },
    })
    const card = await view.findByTestId('chat-delegate-card')
    const summary = card.querySelector('summary')!
    expect(summary.textContent).toContain('결과 미확인')
    expect(requested).toEqual([])
    fireEvent.click(summary)
    await waitFor(() => expect(requested).toEqual(['original']))
    if (executionId === 'different') await view.findByText(/결과 조회 실패/)
    await waitFor(() => expect(summary.textContent).toContain(label))
    expect(summary.textContent).not.toContain('Succeeded')
  })

  it.each([
    ['awaiting_approval', '승인 대기'],
    ['running', '실행 중'],
    ['err', '오류'],
    ['ok', '완료'],
  ])('respects explicit tool status %s in the absence of a result', async (status, label) => {
    const { view } = conversation({ ...input, tool_input: { target: 'reviewer', state: 'Succeeded' }, status }, {})
    const card = await view.findByTestId('chat-delegate-card')
    expect(card.querySelector('summary')?.textContent).toContain(label)
  })
})
