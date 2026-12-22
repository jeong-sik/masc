/**
 * The name and version the Dashboard sends with each GraphQL request (RFC
 * the-registry-knows-who-reads-each-field §3.4). The server puts them into the
 * Hive usage record as `metadata.client` when both come. The version is the
 * source identity the build read when it started (vite.config.ts); without one
 * no version header goes, and the server names no client.
 */

export const GRAPHQL_CLIENT_NAME = 'masc-dashboard'

const CLIENT_NAME_HEADER = 'x-graphql-client-name'
const CLIENT_VERSION_HEADER = 'x-graphql-client-version'

export function graphqlClientHeaders(sourceIdentity: string | null): Readonly<Record<string, string>> {
  return sourceIdentity === null
    ? { [CLIENT_NAME_HEADER]: GRAPHQL_CLIENT_NAME }
    : { [CLIENT_NAME_HEADER]: GRAPHQL_CLIENT_NAME, [CLIENT_VERSION_HEADER]: sourceIdentity }
}

export const GRAPHQL_CLIENT_HEADERS = graphqlClientHeaders(__MASC_SOURCE_IDENTITY__)
