import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { recordedToolOutcomeTone } from '../../lib/recorded-tool-outcome'
import { fetchKeeperToolCallsApi } from './keeper-turn-evidence-api'

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('shows the outcome the server judged and never reads an unknown one as success', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const entries = [
    { outcome: 'deferred' }, { outcome: 'failed' }, { outcome: 'unsettled' }, { outcome: 'succeeded' },
    { outcome: 'not-recorded' }, { outcome: null }, {},
  ].map(fields => ({ ...fields, record_kind: 'tool_call', keeper: 'studio', tool: 'atlassian_getJiraIssue' }))
  vi.stubGlobal('fetch', async () => Response.json({ keeper: 'studio', entries }))
  const response = await fetchKeeperToolCallsApi('studio')
  if (!response.ok) throw Error(response.error.message)
  expect(response.value.entries.map(entry => recordedToolOutcomeTone(entry.outcome))).toEqual([
    'warn', 'bad', 'warn', 'ok', 'bad', 'bad', 'bad',
  ])
})
