import { describe, expect, it } from 'vitest'
import { graphqlOperation, parseGraphqlRequest } from './graphql-request'
import { isDashboardGateRead } from './gate-graphql'
import { isKeepersRosterGqlUrl, parseKeepersGqlVariables } from './keepers-graphql'
import { isKeeperSandboxGqlUrl, KEEPER_SANDBOX_GQL_OP } from './sandboxes-graphql'
import { isLogsReadGqlUrl } from './logs-read-graphql'
import { isPublishedArtifactDetailGqlUrl } from './published-artifacts-graphql'

function get(operationName: string, variables?: unknown) {
  const params = new URLSearchParams({ operationName, documentId: 'dashboard~version~document' })
  if (variables !== undefined) params.set('variables', JSON.stringify(variables))
  return `/graphql?${params}`
}

describe('the Relay operation observed by dashboard fixtures', () => {
  it('distinguishes names from payloads, prefixes and other routes', () => {
    expect(isDashboardGateRead(get('Other', { value: 'DashboardGateQuery' }))).toBe(false)
    expect(isLogsReadGqlUrl(get('LogsReadQueryHistory'))).toBe(false)
    expect(isPublishedArtifactDetailGqlUrl('/graphql-preview?operationName=PublishedArtifactDetailQuery')).toBe(false)
  })

  it('selects the actual operation on a workspace route or a JSON POST', () => {
    const op = 'WorkflowsTabQuery'
    const body = JSON.stringify({ operationName: op, variables: { title: 'PatchbayRelayQuery' } })
    expect(graphqlOperation(`/ws/alpha${get(op)}`)).toBe(op)
    expect(graphqlOperation('/graphql', { method: 'POST', body })).toBe(op)
    expect(graphqlOperation('/graphql?query=WorkflowsTabQuery')).toBeNull()
    expect(graphqlOperation(get('Other'), { method: 'POST', body: '{' })).toBeNull()
  })

  it('does not mistake a roster name in a POST variable for the requested read', () => {
    const body = JSON.stringify({ operationName: 'Unrelated', variables: { name: 'KeeperRosterNamesQuery' } })
    expect(isKeepersRosterGqlUrl('/graphql', { method: 'POST', body })).toBe(false)
  })

  it('requires the selected Keeper in the variables, including when decoding fails', () => {
    const read = get(KEEPER_SANDBOX_GQL_OP)
    expect(isKeeperSandboxGqlUrl(`${read}&query=alpha`, 'alpha')).toBe(false)
    expect(isKeeperSandboxGqlUrl(`${read}&variables=alpha`, 'alpha')).toBe(false)
    expect(isKeeperSandboxGqlUrl(get(KEEPER_SANDBOX_GQL_OP, { keeper: 'alpha' }), 'alpha')).toBe(true)
  })

  it('reads the same values for a document id and a text fallback', () => {
    const op = 'KeeperRosterRelayQuery'
    const vars = { active: false, offset: 0, filter: null, text: '서울 + %' }
    const url = get(op, vars)
    const post = { method: 'POST', body: JSON.stringify({ operationName: op, query: 'query KeeperRosterRelayQuery { __typename }', variables: vars }) }
    expect(parseGraphqlRequest(url)).toEqual({ op, vars })
    expect(parseKeepersGqlVariables('/graphql', post)).toEqual(vars)
    expect(isKeepersRosterGqlUrl('/graphql', post)).toBe(true)
  })
})
