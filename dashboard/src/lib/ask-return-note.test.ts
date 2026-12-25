import { describe, expect, it } from 'vitest'
import { askReturnNote } from './ask-return-note'

describe('askReturnNote', () => {
  it('says that others can read what follows, unless it is a direct message', () => {
    expect(askReturnNote('SLACK_CONVERSATION')).toContain('그 대화에 있는 사람들이 볼 수 있습니다')
    expect(askReturnNote('SLACK_DIRECT_MESSAGE')).toContain('Slack DM')
    expect(askReturnNote('SLACK_DIRECT_MESSAGE')).not.toContain('사람들')
    expect(askReturnNote('DISCORD_CONVERSATION')).toContain('Discord 대화')
    expect(askReturnNote('DISCORD_CONVERSATION')).toContain('그 대화에 있는 사람들이 볼 수 있습니다')
  })

  it('stays silent when the answer goes nowhere an operator must weigh', () => {
    expect(askReturnNote('KEEPER')).toBeNull()
    expect(askReturnNote('ELSEWHERE')).toBeNull()
    expect(askReturnNote('TEAMS_CONVERSATION' as '%future added value')).toBeNull()
  })
})
