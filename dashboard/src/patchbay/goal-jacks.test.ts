import { expect, it } from 'vitest'
import { GOAL_PHASES, parseCanonicalGoalPhase } from '../lib/goal-phase-tone'
import { outJack } from '../lib/patchbay-address'
import { parseOutJack } from './patchbay-model'

it.each(GOAL_PHASES)('routes %s using its wire value, keeping the dashboard phase name', (phase) => {
  const wire = phase.toLowerCase()
  expect(parseCanonicalGoalPhase(` ${wire} `)).toBe(phase)
  expect(parseOutJack(outJack('goal:paper', wire))?.port).toEqual({ kind: 'goal_event', event: phase })
  expect(parseOutJack(outJack('domain:goals', wire))?.port).toEqual({ kind: 'goal_event', event: phase })
})

it('keeps unknown phases out of both goal events and the dashboard phase reader', () => {
  expect(parseCanonicalGoalPhase('not_started')).toBeNull()
  expect(parseOutJack(outJack('goal:paper', 'not_started'))).toBeNull()
})
