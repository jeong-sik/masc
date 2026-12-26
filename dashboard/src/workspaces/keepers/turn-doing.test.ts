import { describe, expect, it } from 'vitest'
import { TURN_RUNNING_PHRASE, turnDoing, turnDoingBesideRows, turnDoingBrief } from './turn-doing'
import type { KeeperActiveTurnPreview, KeeperTurnPreparation, TurnActivity, TurnOpenActivity } from './types'

const response = (channel: 'none' | 'thinking' | 'text', since = 100): TurnOpenActivity => ({
  kind: 'response', channel, started_at_unix: since - 1, since_unix: since,
})
const tool = (name: string, stage: 'requested' | 'executing', since = 100): TurnOpenActivity => ({
  kind: 'tool', tool_use_id: null, name, stage, started_at_unix: since - 1, since_unix: since, cohort: null, reach: null,
})
const preview = (
  activity: TurnActivity,
  open: readonly TurnOpenActivity[] | null,
  preparation: KeeperTurnPreparation | null = null,
): KeeperActiveTurnPreview => ({
  status_text: 'runtime · ' + activity, activity, open_activities: open, preparation, work_context: null,
  text_tail: '', last_tool: null, last_failure: null, runtime_id: null, updated_at_unix: 200, revision: 1,
})
const step = (
  state: KeeperTurnPreparation['state'],
  phase = 'workspace_memory',
  started_at_unix: number | null = 40,
): KeeperTurnPreparation => ({ phase, state, started_at_unix })

describe('what a turn is doing, in one line', () => {
  const several = [response('thinking'), tool('Read', 'requested'), tool('Execute', 'executing', 150), tool('Grep', 'requested')]

  it('tracks preparation step timing and tone, omitting time when absent', () => {
    expect(turnDoing(preview('preparing', [], step('active')))).toMatchObject({ sinceUnix: 40, tone: 'info' })
    expect(turnDoing(preview('preparing', [], step('active', 'wiki', null)))).toMatchObject({ sinceUnix: null, tone: 'info' })
  })

  it('omits time when a preparation step is done', () => {
    expect(turnDoing(preview('preparing', [], step('prepared', 'context')))).toMatchObject({ sinceUnix: null, tone: 'info' })
  })

  it.each(['rejected', 'raised', 'cancelled'] as const)(
    'marks a preparation step that ended %s as bad with no time',
    (state) => {
      expect(turnDoing(preview('preparing', [], step(state, 'tools')))).toMatchObject({ sinceUnix: null, tone: 'bad' })
    },
  )

  it('passes through an unknown preparation step wire name', () => {
    expect(turnDoing(preview('preparing', [], step('active', 'phase_from_a_newer_server'))).phrase)
      .toContain('phase_from_a_newer_server')
  })

  it('prioritizes preparation over open work the same preview still lists', () => {
    const prep = turnDoing(preview('tool', several, step('active', 'prompt')))
    const open = turnDoing(preview('tool', several))
    expect(prep.sinceUnix).toBe(40)
    expect(prep.phrase).not.toBe(open.phrase)
  })

  it('tracks open work tool count, timing, and tone once no preparation is in effect', () => {
    const toolRes = turnDoing(preview('tool', several))
    expect(toolRes).toMatchObject({ sinceUnix: 150, tone: 'info' })
    expect(toolRes.phrase).toContain('Execute')
    expect(toolRes.phrase).toContain('2')
    expect(turnDoing(preview('streaming', [response('text', 120)]))).toMatchObject({ sinceUnix: 120, tone: 'brass' })
  })

  it('falls back to activity tone when nothing is open or the list cannot be read', () => {
    expect(turnDoing(preview('waiting', []))).toMatchObject({ sinceUnix: null, tone: 'warn' })
    expect(turnDoing(preview('tool', null))).toMatchObject({ sinceUnix: null, tone: 'info' })
  })

  it('keeps only the current failure through a retry on the same turn', () => {
    const failed = { ...preview('failed', []), last_failure: 'earlier attempt' }
    expect(turnDoing(failed).fault).toEqual({ kind: 'attempt', detail: failed.last_failure })
    expect(turnDoing({ ...failed, last_failure: null }).fault).toEqual({ kind: 'attempt', detail: null })
    const retry = { ...failed, activity: 'preparing' as const }
    for (const state of ['active', 'prepared'] as const) {
      expect(turnDoing({ ...retry, preparation: step(state, 'failed') }).fault).toBeNull()
    }
    for (const state of ['rejected', 'raised', 'cancelled'] as const) {
      expect(turnDoing({ ...retry, preparation: step(state) }).fault).toEqual({ kind: 'preparation' })
    }
    expect(turnDoing({ ...failed, activity: 'streaming' }).fault).toBeNull()
  })

  it('ignores open work for a failed attempt or a turn that still prepares', () => {
    expect(turnDoing(preview('failed', [tool('Execute', 'executing')]))).toMatchObject({ sinceUnix: null, tone: 'bad' })
    expect(turnDoing(preview('preparing', [tool('Execute', 'executing')]))).toMatchObject({ sinceUnix: null, tone: 'info' })
  })
})

describe('what a turn is doing, beside the rows of its open work', () => {
  it('has no line when the rows below say it', () => {
    expect(turnDoingBesideRows(preview('tool', [tool('Read', 'requested'), tool('Execute', 'executing')]))).toBeNull()
    expect(turnDoingBesideRows(preview('streaming', [response('thinking')]))).toBeNull()
  })

  it('keeps the line for what no row names', () => {
    expect(turnDoingBesideRows(preview('waiting', []))).toMatchObject({ sinceUnix: null, tone: 'warn' })
    expect(turnDoingBesideRows(preview('preparing', [tool('Execute', 'executing')], step('active', 'prompt')))).toMatchObject({
      sinceUnix: 40, tone: 'info',
    })
    expect(turnDoingBesideRows(preview('tool', [tool('Execute', 'executing')], step('active', 'wiki')))).not.toBeNull()
    expect(turnDoingBesideRows(preview('failed', [tool('Execute', 'executing')]))).toMatchObject({
      sinceUnix: null, tone: 'bad',
    })
  })
})

describe('what a turn is doing, for a place too narrow for the sentence', () => {
  it('is the name of one open tool and how many more calls are open, without where the call stands', () => {
    const several = [response('thinking'), tool('Read', 'requested'), tool('Execute', 'executing'), tool('Grep', 'requested')]
    expect(turnDoingBrief(preview('tool', several))).toEqual({ kind: 'tool', name: 'Execute', otherCalls: 2 })
    expect(turnDoingBrief(preview('tool', [tool('Read', 'requested')]))).toEqual({ kind: 'tool', name: 'Read', otherCalls: 0 })
  })

  it('returns words kind when the turn names no tool', () => {
    expect(turnDoingBrief(preview('streaming', [response('thinking')])).kind).toBe('words')
    expect(turnDoingBrief(preview('waiting', [])).kind).toBe('words')
    expect(turnDoingBrief(preview('tool', null)).kind).toBe('words')
  })

  it('prioritizes preparation or failed attempt over an open tool', () => {
    const open = [tool('Execute', 'executing')]
    expect(turnDoingBrief(preview('tool', open, step('active', 'wiki'))).kind).toBe('words')
    expect(turnDoingBrief(preview('preparing', open, step('cancelled', 'context'))).kind).toBe('words')
    expect(turnDoingBrief(preview('failed', open)).kind).toBe('words')
  })

  it('uses TURN_RUNNING_PHRASE when no preview has described the turn yet', () => {
    expect(turnDoingBrief(null)).toEqual({ kind: 'words', words: TURN_RUNNING_PHRASE })
    expect(TURN_RUNNING_PHRASE.length).toBeGreaterThan(0)
  })
})
