// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import type { IdentityConnection } from './keeper-identity-connections'
import type { KeeperToolCallEntry } from './types'
import { connectorCalls, type TimelineSource } from './connector-timeline-model'
import { repeatedCalls, streamItems } from './connector-timeline-turns'
import { ConnectorTimeline } from './connector-timeline'

const jira: IdentityConnection = { providerId: 'atlassian', providerLabel: 'Atlassian', state: { kind: 'on' } }
const source: TimelineSource = { name: 'digest', ownership: { kind: 'operator' }, connections: [jira] }
const fingerprint = (n: number) => n.toString(16).padStart(64, '0')
const call = (ts: number, turn: number | undefined, input: number, extra: Partial<KeeperToolCallEntry> = {}): KeeperToolCallEntry => ({
  ts, keeper: 'digest', tool: 'atlassian_searchJiraIssuesUsingJql', record_kind: 'tool_call', duration_ms: 20, wire_outcome: 'ok',
  execution_id: `exec-${ts}`, input: { jql: `q${input}` }, output: null,
  ...(turn !== undefined && { keeper_turn_id: turn, input_fingerprint: fingerprint(input) }), ...extra,
})
const at = new Date(2026, 11, 19, 21, 0, 0).getTime() / 1000

afterEach(() => cleanup())

describe('Connector calls by Keeper turn', () => {
  // Newest first, as the timeline lists them: turn 8 made three calls, turn 7
  // made two, and a call without a recorded turn stays on its own line.
  const rows = connectorCalls(source, [
    call(at + 62, 8, 1), call(at + 61, 8, 2), call(at + 60, 8, 3, { wire_outcome: 'error' }),
    call(at + 30, undefined, 9),
    call(at + 2, 7, 1), call(at + 1, 7, 2),
  ])

  it('puts a turn of several calls where its newest call stands and leaves the rest alone', () => {
    const items = streamItems(rows)
    expect(items.map(item => item.kind === 'turn' ? `turn ${item.turn}:${item.rows.length}` : 'row')).toEqual([
      'turn 8:3', 'row', 'turn 7:2',
    ])
    expect(streamItems(rows.slice(3, 5)).map(item => item.kind)).toEqual(['row', 'row'])
  })

  it('marks the calls that send the same input to the same tool as the previous turn', () => {
    const repeats = repeatedCalls(rows)
    expect([...repeats.values()]).toEqual([7, 7])
    expect(rows.filter(row => repeats.has(row.id)).map(row => row.entry.input)).toEqual([{ jql: 'q1' }, { jql: 'q2' }])
    const otherTool = connectorCalls(source, [call(at + 9, 8, 1, { tool: 'atlassian_getJiraIssue' }), call(at, 7, 1)])
    expect(repeatedCalls(otherTool).size).toBe(0)
  })

  it('keeps a Keeper recreated under the same name apart by its trace', () => {
    const again = connectorCalls(source, [
      call(at + 9, 1, 5, { trace_id: 'new' }), call(at + 8, 1, 6, { trace_id: 'new' }),
      call(at + 1, 1, 5, { trace_id: 'old' }), call(at, 1, 6, { trace_id: 'old' }),
    ])
    expect(streamItems(again).map(item => item.kind === 'turn' ? item.rows.length : 0)).toEqual([2, 2])
    expect(repeatedCalls(again).size).toBe(2)
  })

  it('folds a turn into one line that opens to its calls', () => {
    const view = render(html`<${ConnectorTimeline} sources=${[source]} rows=${rows} sourcesReady renderResult=${() => null} />`)
    const turn = view.getByRole('group', { name: 'digest · 턴 #8 · 보이는 호출 3건' })
    expect(within(turn).getByText(/턴 #7 반복 2건/)).toBeTruthy()
    expect(within(turn).getByText('실패 1건')).toBeTruthy()
    expect(within(turn).getByText('×3')).toBeTruthy()
    expect(within(turn).queryAllByRole('article')).toHaveLength(0)
    fireEvent.click(within(turn).getByRole('button', { name: /턴 #8 · 보이는 호출 3건/ }))
    expect(within(turn).getAllByRole('article')).toHaveLength(3)
    expect(view.getAllByRole('article')).toHaveLength(4)
  })
})
