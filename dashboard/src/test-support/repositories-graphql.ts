/** What `ReposReadsQuery` answers, for the tests that open the repository page. */
import { graphqlOperation } from './graphql-request'

export function isRepositoriesRead(input: RequestInfo | URL, init?: RequestInit): boolean {
  return graphqlOperation(input, init) === 'ReposReadsQuery'
}

/** A repository as the server gives it: read whole, synced, and not on GitHub. */
export function gqlRepository(id: string, over: Readonly<Record<string, unknown>> = {}) {
  return {
    id: `Repository:${id}`,
    repositoryId: id,
    name: id,
    resolvedLocalPath: `/workspace/${id}`,
    status: 'ACTIVE',
    errorMessage: null,
    autoSync: true,
    updatedAt: 1_700_000_000,
    slug: null,
    pulls: { __typename: 'PullsNotGithub' },
    ...over,
  }
}

/** `reading` is what the server says of its reading of GitHub as a whole. */
export function gqlRepositories(
  repositories: readonly unknown[],
  reading: Readonly<Record<string, unknown>> = {},
) {
  return {
    data: {
      repositories,
      repositoryPulls: {
        repositoriesError: null,
        reader: { __typename: 'PullsReaderReady' },
        keepers: { __typename: 'PullsKeepersListed' },
        ...reading,
      },
    },
  }
}
