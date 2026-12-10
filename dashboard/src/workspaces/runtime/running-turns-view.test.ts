import { describe, expect, it } from 'vitest'
import type { ReceivedTurnPreview } from '../keepers/chat-turn-progress'
import { NO_FLEET_TURN_PREVIEWS, type FleetTurnPreviews } from '../keepers/fleet-turn-previews'
import type { KeeperActiveTurn, KeeperActiveTurnPreview, TurnOpenActivity } from '../keepers/types'
import { runningTurnsHead, runningTurnsView, type KeeperTurnRead } from './running-turns-view'
import type { RuntimeResolution } from './types'

const preview = (over: Partial<KeeperActiveTurnPreview>): KeeperActiveTurnPreview => ({
  status_text: 'said by the server', activity: 'waiting', open_activities: [], preparation: null, work_context: null,
  text_tail: '', last_tool: null, last_failure: null, runtime_id: null, updated_at_unix: 120, revision: 1, ...over,
})
const turn = (ownerKey: string, p: KeeperActiveTurnPreview | null): KeeperActiveTurn => ({
  lane: 'main', owner_key: ownerKey, started_at_unix: 100, preview: p,
})
const running = (t: KeeperActiveTurn): KeeperTurnRead => ({ status: 'ok', active: t })
const tool = (name: string): TurnOpenActivity => ({
  kind: 'tool', tool_use_id: null, name, stage: 'executing', started_at_unix: 110, since_unix: 110, cohort: null, reach: null,
})
const runtime = (id: string, provider: string, model: string): RuntimeResolution => ({
  id, provider, provider_id: id.split('.')[0] ?? id, model, effective_max_context: 200_000, max_context_source: 'capability',
  max_output_tokens: null, is_local: false, is_default: false, quota_rest: null,
  standing: { state: 'verified', cause: null, until: null, until_by: null }, last_success: null,
})

const runtimes = new Map([
  ['cc.opus', runtime('cc.opus', 'Claude Code', 'claude-opus-5-5')],
  ['zai.glm', runtime('zai.glm', 'Z.AI Coding', 'glm-5.3-flash')],
])
const WORK = { key: 'account:cc-work', title: 'Claude Code (work)' }
const accountByRuntime = new Map([['cc.opus', WORK]])

describe('the turns running now (RFC quotas D2)', () => {
  it('names each open turn by Keeper with its activity, account and model', () => {
    const turns = new Map<string, KeeperTurnRead>([
      ['zeta', running(turn('z', preview({ activity: 'streaming', runtime_id: 'cc.opus', updated_at_unix: 130 })))],
      ['alpha', running(turn('a', preview({ activity: 'tool', runtime_id: 'zai.glm', open_activities: [tool('Bash'), tool('Read')] })))],
      ['mid', running(turn('m', preview({ activity: 'preparing' })))],
      ['idle', { status: 'ok', active: null }],
    ])
    const view = runningTurnsView(turns, NO_FLEET_TURN_PREVIEWS, runtimes, accountByRuntime)

    expect(view.rows.map((row) => [row.keeper, row.activity, row.tools, row.account, row.model, row.movedAt])).toEqual([
      // A runtime no account read names is shown by its provider.
      ['alpha', 'tool', ['Bash', 'Read'], { key: 'provider:zai', title: 'Z.AI Coding' }, 'glm-5.3-flash', 120],
      // A turn before its first attempt names no runtime.
      ['mid', 'preparing', [], null, null, 120],
      ['zeta', 'streaming', [], WORK, 'claude-opus-5-5', 130],
    ])
    expect(view.counts).toEqual({ streaming: 1, tool: 1, waiting: 0, preparing: 1, failed: 0, unobserved: 0 })
    expect(runningTurnsHead(view)).toBe('턴 3 · 받는 중 1 · 도구 1 · 준비 1')
  })

  it('lays a later preview from the stream over its own turn', () => {
    const turns = new Map([['alpha', running(turn('a', preview({ activity: 'waiting', runtime_id: 'cc.opus', revision: 1 })))]])
    const later: ReceivedTurnPreview = {
      ownerKey: 'a', receivedAt: 0, live: true,
      preview: preview({ activity: 'tool', runtime_id: 'zai.glm', open_activities: [tool('Grep')], revision: 2, updated_at_unix: 140 }),
    }
    const other: ReceivedTurnPreview = { ...later, ownerKey: 'another-turn', preview: preview({ activity: 'failed', revision: 9 }) }
    const previews: FleetTurnPreviews = new Map([['alpha', [later, other]]])

    const [row] = runningTurnsView(turns, previews, runtimes, accountByRuntime).rows
    // A failover moves the row to the new runtime's account and model.
    expect(row).toMatchObject({ activity: 'tool', tools: ['Grep'], runtimeId: 'zai.glm', account: { title: 'Z.AI Coding' }, movedAt: 140 })
  })

  it('names a tool turn by its last tool and an account the runtime document does not hold', () => {
    const turns = new Map<string, KeeperTurnRead>([
      // A list of open work the dashboard could not read names no open tool.
      ['tooling', running(turn('t', preview({ activity: 'tool', runtime_id: 'cc.opus', open_activities: null, last_tool: 'Edit' })))],
      // Only a tool turn says which tools it runs.
      ['talking', running(turn('k', preview({ activity: 'streaming', runtime_id: 'cc.opus', open_activities: [tool('Bash')] })))],
      // The account read lists a runtime the runtime document no longer holds.
      ['moved', running(turn('m', preview({ activity: 'waiting', runtime_id: 'cc.old' })))],
    ])
    const view = runningTurnsView(turns, NO_FLEET_TURN_PREVIEWS, runtimes, new Map([...accountByRuntime, ['cc.old', { key: 'account:cc-old', title: 'Claude Code (old)' }]]))

    expect(view.rows.map((row) => [row.keeper, row.tools, row.account?.title, row.model])).toEqual([
      ['moved', [], 'Claude Code (old)', null],
      ['talking', [], 'Claude Code (work)', 'claude-opus-5-5'],
      ['tooling', ['Edit'], 'Claude Code (work)', 'claude-opus-5-5'],
    ])
  })

  it('keeps a runtime the document does not hold by its id and counts what it cannot read', () => {
    const turns = new Map<string, KeeperTurnRead>([
      ['gone', running(turn('g', preview({ activity: 'streaming', runtime_id: 'removed.rt' })))],
      ['quiet', running(turn('q', null))],
      ['odd', running(turn('o', preview({ activity: 'a word from a newer server' })))],
      ['lost', { status: 'unavailable', active: null }],
    ])
    const view = runningTurnsView(turns, NO_FLEET_TURN_PREVIEWS, runtimes, accountByRuntime)

    expect(view.rows.map((row) => [row.keeper, row.activity, row.runtimeId, row.account, row.model, row.movedAt])).toEqual([
      ['gone', 'streaming', 'removed.rt', null, null, 120],
      ['odd', 'unobserved', null, null, null, 120],
      // A turn with no preview moved last when it started.
      ['quiet', 'unobserved', null, null, null, 100],
    ])
    expect(view.unread).toEqual(['lost'])
    expect(runningTurnsHead(view)).toBe('턴 3 · 받는 중 1 · 활동 모름 2')
  })
})
