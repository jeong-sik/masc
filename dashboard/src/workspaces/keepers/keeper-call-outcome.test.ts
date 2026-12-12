import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { recordedToolOutcome } from '../../lib/recorded-tool-outcome'
import { makeSignedInSession } from '../../test-support/auth-session'
import { fetchKeeperToolCallsApi, recordedToolOutcomeTone } from './keepers-api'

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

it('keeps an approval distinct from success and does not promote invalid decisions to wire success', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const entries = [
    { disposition: 'deferred', wire_outcome: 'ok' },
    { disposition: 'failed', wire_outcome: 'ok' },
    { disposition: null, wire_outcome: 'ok' },
    { disposition: 'not-recorded', wire_outcome: 'ok' },
    { wire_outcome: ' ok ' },
    { wire_outcome: null },
    { wire_outcome: 'ok' },
    {},
  ].map(fields => ({ ...fields, record_kind: 'tool_call', keeper: 'studio', tool: 'atlassian_getJiraIssue' }))
  vi.stubGlobal('fetch', async () => Response.json({ keeper: 'studio', entries }))
  const response = await fetchKeeperToolCallsApi('studio')
  if (!response.ok) throw Error(response.error.message)
  expect(response.value.entries.map(entry => recordedToolOutcomeTone(entry))).toEqual([
    'warn', 'bad', 'bad', 'bad', 'bad', 'bad', 'ok', 'warn',
  ])
  expect(response.value.entries.map(entry => recordedToolOutcome({ ...entry }))).toEqual(
    entries.map(recordedToolOutcome),
  )
})
