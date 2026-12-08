/**
 * The Tools tab's MCP client read (`mcp-clients-reads.ts`).
 *
 * `Query.mcpClients` is read once for the "MCP 클라이언트" sub-section and the
 * answer lives in the Relay store (`core/relay-store-read.ts`). The tab starts
 * the read when the sub-section is chosen and on the Observer changes below;
 * the sub-section reads the store through `useStoreRead`.
 */

import mcpClientsQueryNode, {
  type ToolsTabMcpClientsQuery,
} from '../../__generated__/ToolsTabMcpClientsQuery.graphql'
import { createStoreRead } from '../../core/relay-store-read'

/** How long an answer is taken as current when nothing has invalidated it. */
export const MCP_CLIENTS_TTL_MS = 15_000

/** Topics that make the answer stale. */
const MCP_CLIENTS_TOPICS: readonly string[] = ['clients', 'ide_presence']

/**
 * Observer topics that start a read while the sub-section is open.
 * `dataset_invalidation` names the dataset it covers only in its payload, so
 * a frame of that kind is a reason to read whatever it covers.
 */
export const MCP_CLIENTS_CHANGE_TOPICS: ReadonlySet<string> = new Set([
  ...MCP_CLIENTS_TOPICS,
  'dataset_invalidation',
])

export const mcpClientsRead = createStoreRead<ToolsTabMcpClientsQuery>({
  key: 'runtime:mcp-clients',
  node: mcpClientsQueryNode,
  variables: {},
  ttlMs: MCP_CLIENTS_TTL_MS,
  topics: MCP_CLIENTS_TOPICS,
})

/**
 * Starts the read on the event that opens the sub-section, so the answer is
 * on its way before the sub-section mounts. Within the TTL it keeps the answer
 * it has.
 */
export function preloadToolsTabMcpClients(): void {
  void mcpClientsRead.refresh('route')
}

/** An Observer change that touches the clients: the answer is stale, read again. */
export function readMcpClientsAfterChange() {
  mcpClientsRead.invalidate()
  return mcpClientsRead.refresh('sse')
}
