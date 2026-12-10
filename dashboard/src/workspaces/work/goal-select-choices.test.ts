import { describe, expect, it } from 'vitest'
import { goalSelectChoices, type GoalPhase } from './types'

const GOALS: readonly { readonly id: string; readonly phase: GoalPhase }[] = [
  { id: 'executing', phase: 'Executing' },
  { id: 'verifying', phase: 'Verifying' },
  { id: 'awaiting', phase: 'Awaiting_confirmation' },
  { id: 'blocked', phase: 'Blocked' },
  { id: 'paused', phase: 'Paused' },
  { id: 'completed', phase: 'Completed' },
  { id: 'dropped', phase: 'Dropped' },
]

const OPEN_IDS = ['executing', 'verifying', 'awaiting', 'blocked', 'paused']

describe('goalSelectChoices', () => {
  // A task can only be linked to a goal that is still going: offering a
  // Completed or Dropped one invited a link nobody works toward.
  it('offers only open goals when nothing is picked', () => {
    expect(goalSelectChoices(GOALS, '').map((g) => g.id)).toEqual(OPEN_IDS)
  })

  // A goal picked while open can close before the person submits. Dropping it
  // from the list would leave the select showing another choice while it
  // still sends the closed one.
  it('keeps the picked goal after it has closed', () => {
    expect(goalSelectChoices(GOALS, 'completed').map((g) => g.id)).toEqual([...OPEN_IDS, 'completed'])
  })
})
