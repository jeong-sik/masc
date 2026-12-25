import { graphqlOperation } from './graphql-request'

/** Whether a request reads which workspace the dashboard shows. */
export function isWorkspacePathsRead(input: RequestInfo | URL, init?: RequestInit): boolean {
  return graphqlOperation(input, init) === 'DashboardShellPathsQuery'
}

/** The workspace at `basePath`, whose MASC folder is where it always is. */
export function workspacePathsReply(basePath: string): Response {
  return Response.json({
    data: { dashboardShell: { paths: { effectiveBasePath: basePath, effectiveMascRoot: `${basePath}/.masc` } } },
  })
}
