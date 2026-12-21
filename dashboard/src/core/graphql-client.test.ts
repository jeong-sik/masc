import { describe, expect, it } from 'vitest'
import { GRAPHQL_CLIENT_NAME, graphqlClientHeaders } from './graphql-client'

describe('graphqlClientHeaders', () => {
  it('names the Dashboard and sends the source identity as the version', () => {
    expect(graphqlClientHeaders('0123abcd/clean')).toEqual({
      'x-graphql-client-name': GRAPHQL_CLIENT_NAME,
      'x-graphql-client-version': '0123abcd/clean',
    })
  })

  it('sends no version header without a source identity', () => {
    expect(graphqlClientHeaders(null)).toEqual({ 'x-graphql-client-name': 'masc-dashboard' })
  })
})
