// A token may deliberately omit optional directories and message history.
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, render } from '@testing-library/react'
import type { SlackAppRow } from '../../api/schemas/gate-connectors'
import { SLACK_BOT_OPTIONS, SLACK_REQUIRED_BOT_SCOPES } from './slack-agent-manifest'
import { slackAppMissingScopes, slackAppMissingScopesNote } from './slack-app-meta'

function keeperApp(granted_scopes: readonly string[] | null): SlackAppRow {
  return {
    keeper_name: 'sol',
    phase: 'open',
    connected: true,
    gateway_state: 'connected',
    bot_user_id: 'USOL',
    bot_name: null,
    workspace_id: 'TSOL',
    workspace_name: null,
    error: null,
    granted_scopes: granted_scopes === null ? null : [...granted_scopes],
  }
}

describe('slackAppMissingScopesNote', () => {
  afterEach(cleanup)

  it('separates missing core scopes from optional features, even on an empty grant', () => {
    const app = keeperApp([])
    const { getByTestId } = render(slackAppMissingScopesNote(app))
    const warning = getByTestId('slack-app-missing-scopes')
    expect(warning.textContent).toContain('users:read')
    expect(warning.textContent).toContain('chat:write')
    expect(warning.textContent).not.toContain('groups:read')
    expect(warning.textContent).not.toContain('mpim:history')
    const options = getByTestId('slack-app-optional-scopes')
    expect(options.textContent).toContain('mpim:history')
    expect(options.textContent).toContain('message.mpim')
  })

  it('does not prompt to expand a token that supports bot DMs and mentions', () => {
    const app = keeperApp([...SLACK_REQUIRED_BOT_SCOPES, 'groups:read'])
    const { getByTestId, queryByTestId } = render(slackAppMissingScopesNote(app))
    expect(queryByTestId('slack-app-missing-scopes')).toBeNull()
    const options = getByTestId('slack-app-optional-scopes')
    expect(options.hasAttribute('open')).toBe(false)
    const scopes = [...options.querySelectorAll('code')].map(node => node.textContent)
    expect(scopes).not.toContain('groups:read')
    expect(scopes).toContain('groups:history')
    expect(scopes).toContain('usergroups:read')
  })

  it('shows no notices for a fully provisioned token, including unrelated grants', () => {
    const app = keeperApp([...SLACK_REQUIRED_BOT_SCOPES, ...SLACK_BOT_OPTIONS.map(row => row.scope), 'commands'])
    expect(slackAppMissingScopes(app)).toEqual({ required: [], optional: [] })
    expect(slackAppMissingScopesNote(app)).toBeNull()
  })

  it('does not infer grants from a missing header', () => {
    const app = keeperApp(null)
    expect(slackAppMissingScopes(app)).toBeNull()
    expect(slackAppMissingScopesNote(app)).toBeNull()
  })
})
