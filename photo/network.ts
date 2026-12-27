/** The server behind the page. `globalThis.studio` is the stand-in worker, and `globalThis.board` is how its network behaves. */
import { designStudio } from '@dash/test-support/design-worker'
import { gqlDashboardGateData, gqlKeeperAsksListData, isDashboardGateRead, isKeeperAsksOpenRead } from '@dash/test-support/gate-graphql'
import { parseGraphqlRequest } from '@dash/test-support/graphql-request'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '@dash/test-support/keeper-tool-approvals'
import { makeKeepersRosterGqlEnvelope } from '@dash/test-support/keepers-graphql'
import { isLaneAddonsRelayUrl } from '@dash/test-support/lane-addons-graphql'
import { designs, files } from './kept'

/** `lose` answers of a person never come back. `offline` calls to the worker do not either. */
const board = { lose: 0, offline: false }
const studio = designStudio({
  designs, files,
  between: async (path) => {
    if (board.offline || (path.endsWith('/ask-answer') && board.lose > 0)) {
      if (!board.offline) board.lose -= 1
      throw new TypeError('Failed to fetch')
    }
    return undefined
  },
})
Object.assign(globalThis, { studio, board })

const reply = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
/** The person who is signed in, as makeSignedInSession has them. */
const PERSON = 'acct-admin-1'
const SESSION: Readonly<Record<string, unknown>> = {
  '/health': { status: 'ok', account_mode: 'Multi_account', auth_methods: { google: true, github: false, local_operator: false } },
  '/auth/session': { user_id: PERSON, expires_at_ms: Date.now() + 3_600_000, csrf_token: 'csrf-test-token' },
  '/api/v1/auth/whoami': { principal: { kind: 'human', id: PERSON }, role: 'admin', binding: { kind: 'browser_session' }, workspace_id: 'default' },
}
const KEEPERS = [
  ...['bakery', 'desk', 'flour', 'night-shift', 'poster', 'rye', 'sesame', 'workshop'].map(name => ({ name })),
  { name: 'minas-own', ownership: { kind: 'person', owner_account_id: 'acct-mina' } },
]

globalThis.fetch = async (input, init) => {
  const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
  const session = SESSION[new URL(url, location.href).pathname]
  if (session !== undefined) return reply(session)
  if (isLaneAddonsRelayUrl(url)) return reply(studio.addons())
  if (isKeeperToolApprovalsRead(url)) return reply({ data: keeperToolApprovalsData() })
  if (isKeeperAsksOpenRead(url)) return reply({ data: gqlKeeperAsksListData() })
  if (isDashboardGateRead(url)) return reply({ data: gqlDashboardGateData() })
  switch (parseGraphqlRequest(url, init)?.op) {
    case 'KeeperRosterRelayQuery': return reply(makeKeepersRosterGqlEnvelope({ keepers: KEEPERS }))
    case 'InboxGoalConfirmationsQuery': return reply({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
  }
  if (url.includes('/scheduled-automation/failures')) {
    return reply({
      schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true,
      requests: [], truncated: false, next_cursor: null,
    })
  }
  const answer = await studio.fetch(url, init)
  if (answer !== undefined) {
    // The worker reads what the host kept a moment later.
    if (url.includes('/ask-answer')) setTimeout(studio.hear, 700)
    return answer
  }
  // Every other list of the shell stays unread.
  return new Promise(() => {})
}
