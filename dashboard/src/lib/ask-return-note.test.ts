import { describe, expect, it } from 'vitest'
import { askReturnNote } from './ask-return-note'

describe('askReturnNote', () => {
  it('returns a note for external channels and null when the answer stays internal or unknown', () => {
    expect(askReturnNote('SLACK_CONVERSATION')).not.toBeNull()
    expect(askReturnNote('SLACK_DIRECT_MESSAGE')).not.toBeNull()
    expect(askReturnNote('DISCORD_CONVERSATION')).not.toBeNull()
    expect(askReturnNote('KEEPER')).toBeNull()
    expect(askReturnNote('ELSEWHERE')).toBeNull()
    expect(askReturnNote('TEAMS_CONVERSATION' as '%future added value')).toBeNull()
  })
})
