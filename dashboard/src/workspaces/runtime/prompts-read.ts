/**
 * The read behind the shared prompts. The page and its presets draw the answer, and a write whose outcome is not known
 * has it read again (`prompt-writes.ts`).
 *
 * No notice names the prompts. What another session saved is seen when the list is read again: when the page opens and
 * the answer is no longer current, on the refresh button, and when a write finds another text than the one it was over.
 */

import promptsTabCatalogQueryNode, { type PromptsTabCatalogQuery } from '../../__generated__/PromptsTabCatalogQuery.graphql'
import { createStoreRead } from '../../core/relay-store-read'

/** How long an answer is taken as current. */
const PROMPTS_TTL_MS = 30_000

export const promptsRead = createStoreRead<PromptsTabCatalogQuery>({
  key: 'runtime:prompts',
  node: promptsTabCatalogQueryNode,
  variables: {},
  ttlMs: PROMPTS_TTL_MS,
  topics: [],
})

/** Reads the list again, and says whether it could be read. A read that a later one replaced ends at once, so the later one is waited for. */
export async function rereadPrompts(): Promise<boolean> {
  const read = await promptsRead.refresh('manual')
  const last = read.kind === 'value' && read.stale ? await promptsRead.refresh('mount') : read
  return last.kind === 'value'
}
