// RFC a-slack-app-shows-the-scopes-it-lacks-and-learns-its-channel-names D2:
// an app row says which of the manifest's bot scopes Slack did not grant, and
// says nothing when it lacks none or when Slack named no scopes.

import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import type { SlackAppRow } from '../../api/schemas/gate-connectors'
import { SLACK_AGENT_BOT_SCOPES } from './slack-agent-manifest'
import { slackAppMissingScopes, slackAppMissingScopesNote } from './slack-app-meta'

function keeperApp(granted_scopes: readonly string[] | null): SlackAppRow {
  return {
    kind: 'keeper',
    keeper_name: 'sol',
    phase: 'open',
    connected: true,
    gateway_state: 'connected',
    bot_user_id: 'USOL',
    bot_name: null,
    workspace_id: 'TSOL',
    workspace_name: null,
    error: null,
    remaining_channels: [],
    remaining_direct_messages: [],
    granted_scopes: granted_scopes === null ? null : [...granted_scopes],
  }
}

function noteText(app: SlackAppRow): string | null {
  const note = slackAppMissingScopesNote(app)
  if (note === null) return null
  const { getByTestId } = render(note)
  return getByTestId('slack-app-missing-scopes').textContent
}

describe('slackAppMissingScopesNote', () => {
  afterEach(cleanup)

  it('names the manifest scopes Slack did not grant, in the manifest order, with the way to add them', () => {
    const granted = SLACK_AGENT_BOT_SCOPES.filter(
      (scope) => !['groups:read', 'groups:history', 'mpim:read'].includes(scope),
    )
    const app = keeperApp(granted)
    expect(slackAppMissingScopes(app)).toEqual(['groups:history', 'groups:read', 'mpim:read'])
    const text = noteText(app)
    expect(text).toContain('3개')
    expect(text).toContain('groups:history, groups:read, mpim:read')
    expect(text).toContain('api.slack.com')
    expect(text).toContain('앱 토큰과 봇 토큰을 다시 넣어 저장하세요')
  })

  it('says nothing when the token holds every manifest scope, extra ones included', () => {
    const app = keeperApp([...SLACK_AGENT_BOT_SCOPES, 'commands'])
    expect(slackAppMissingScopes(app)).toEqual([])
    expect(noteText(app)).toBeNull()
  })

  it('says nothing when Slack named no scopes: what the app lacks is unknown, not nothing', () => {
    const app = keeperApp(null)
    expect(slackAppMissingScopes(app)).toBeNull()
    expect(noteText(app)).toBeNull()
  })
})
