import { describe, expect, it } from 'vitest'
import { groupedLines, rosterGroupKey, type RosterLine } from './keeper-roster-groups'
import type { KeeperRosterItem } from './types'

const keeper = (name: string, group: string | null | undefined, more: Partial<KeeperRosterItem> = {}): KeeperRosterItem => ({
  name, ownership: { kind: 'operator' }, status: 'running', phase: 'running', health: 'healthy', paused: false, keepalive_running: true,
  activation_mode: 'autonomous', runtime_id: 'main', sandbox_profile: 'microvm', group,
  context_ratio: 0.4, context_tokens: 1, context_max: 2, context_unavailable_reason: null, attention: { state: 'clear' },
  runtime_blocker_summary: null, last_failure: null, directory_issue: null, turns_24h: 3,
  candle_balance_milli: '0', portrait_equipment: null, chat_control_token: null, active_turn: null,
  ...more,
})
const turn = { lane: 'autonomous', owner_key: 'A', started_at_unix: 10, preview: null } as const
const told = (lines: readonly RosterLine[]) => lines.map((line) => line.kind === 'group' ? `[${line.key}]` : line.key)

describe('groupedLines', () => {
  const keepers = [keeper('ada', 'art'), keeper('bo', 'art'), keeper('cy', 'ops'), keeper('di', null), keeper('ed', undefined)]

  it('puts every Keeper under the heading of its group, and tells no group from a group that was not read', () => {
    expect(told(groupedLines(keepers, [], null)))
      .toEqual(['[:art]', 'ada', 'bo', '[:ops]', 'cy', '[::none]', 'di', '[::unread]', 'ed'])
  })

  it('leaves out the Keepers of a closed group, all but the one on display', () => {
    const closed = [rosterGroupKey('art'), rosterGroupKey(null)]
    expect(told(groupedLines(keepers, closed, 'bo'))).toEqual(['[:art]', 'bo', '[:ops]', 'cy', '[::none]', '[::unread]', 'ed'])
  })

  it('counts the whole group on its heading, closed or open', () => {
    const lines = groupedLines([
      keeper('ada', 'art', { active_turn: turn }),
      keeper('bo', 'art', { attention: { state: 'blocked', summary: 'key refused' } }),
      keeper('cy', 'art'),
    ], [rosterGroupKey('art')], null)
    expect(lines).toEqual([
      { kind: 'group', key: ':art', group: { key: ':art', group: 'art', size: 3, working: 1, stuck: 1, open: false } },
    ])
  })

  it('keeps a group apart from what the words for no group stand for', () => {
    const lines = groupedLines([keeper('ada', 'none'), keeper('bo', null)], [], null)
    expect(new Set(told(lines)).size).toBe(4)
  })
})
