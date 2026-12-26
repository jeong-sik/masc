import { expect, it } from 'vitest'
import { GOAL_PHASE_COPY } from '../lib/copy'
import { GOAL_PHASES, parseCanonicalGoalPhase } from '../lib/goal-phase-tone'
import { outJack } from '../lib/patchbay-address'
import { GOAL_PHASE_OPTIONS, outEventLabel, parseOutJack } from './patchbay-model'

it.each(GOAL_PHASES)('routes %s by its wire value and shows the same phase as the gate editor', (phase) => {
  const wire = phase.toLowerCase()
  expect(parseCanonicalGoalPhase(` ${wire} `)).toBe(phase)
  const choice = GOAL_PHASE_OPTIONS.find((option) => option.value === wire)
  if (choice === undefined) throw new Error(`Gate editor has no choice for ${wire}`)
  expect(choice.label).toBe(GOAL_PHASE_COPY[phase].ko)
  for (const owner of ['goal:paper', 'domain:goals']) {
    const address = outJack(owner, wire)
    const jack = parseOutJack(address)
    if (jack === null) throw new Error(`Cannot read ${address}`)
    expect(jack.port).toEqual({ kind: 'goal_event', event: phase })
    expect(outEventLabel(jack)).toBe(choice.label)
  }
})

it('keeps unknown phases out of both goal events and the dashboard phase reader', () => {
  expect(parseCanonicalGoalPhase('not_started')).toBeNull()
  expect(parseOutJack(outJack('goal:paper', 'not_started'))).toBeNull()
})
