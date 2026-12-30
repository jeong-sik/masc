/**
 * Which recorded tool results the chat reads on its own, and how it names the
 * cards and groups whose open state it keeps.
 */

import { mayBeBrowserRun } from './browser-run'
import {
  toolStatusMeta,
  type ChatBlockPrefs,
  type ParsedTranscriptEntry,
  type TranscriptDisplayItem,
} from './chat-blocks'
import { isToolInFlight } from './chat-live-tools'
import { connectorPresentation, type ConnectorPresentation } from './connector-recorded'
import { connectorTemplate } from './connector-results'
import { mayHaveToolImages } from './tool-result-presentation'
import type { ToolResultState } from './tool-result-state'
import type { ChatToolBlock } from './types'

/** With every tool card open, only the latest results are read without a click. */
const MAX_AUTO_READ_RESULTS = 8

/** What the signed-in account may read of a recorded call. */
export interface ToolReader {
  readonly canReadPrivate: boolean
  readonly isAdmin: boolean
}

export function turnToolsKey(messageId: string): string {
  return `turn-tools:${messageId}`
}

export function toolCardKey(
  messageId: string,
  tool: Pick<ChatToolBlock, 'streamKey'> | undefined,
  index: number,
): string {
  return `${messageId}:tool:${tool?.streamKey ?? index}`
}

export function executionKey(executionId: string): string {
  return `exec:${executionId}`
}

export function readOnOpen(tool: ChatToolBlock): boolean {
  // An inline result can omit the original MCP index. Opening a real
  // execution explicitly should still load its authoritative page.
  // A browser run that failed says in its original how far it came.
  return !tool.inferredName && (toolStatusMeta(tool.status).tone !== 'bad' || mayBeBrowserRun(tool.name, tool.args))
}

export function toolTemplate(tool: ChatToolBlock, reader: ToolReader): ReturnType<typeof connectorTemplate> {
  return reader.canReadPrivate && !tool.inferredName ? connectorTemplate(tool.name) : undefined
}

export function needsOriginal(tool: ChatToolBlock, reader: ToolReader): boolean {
  return !tool.result
    || (!!tool.executionId && !!toolTemplate(tool, reader) && readOnOpen(tool))
    || (!tool.inferredName && reader.isAdmin && (!!tool.tracePreview || mayHaveToolImages(tool.result)))
}

/** The calls whose recorded result has a service card. The group, card and
 *  result pane share this answer. It leaves out raw arguments, errors, partial
 *  results and unrecognised documents, so none of them opens on its own. */
export function connectorCards(
  entries: readonly ParsedTranscriptEntry[],
  results: Readonly<Record<string, ToolResultState>>,
  reader: ToolReader,
  keeperName: string,
  epoch: number,
): ReadonlyMap<ChatToolBlock, ConnectorPresentation> {
  const cards = new Map<ChatToolBlock, ConnectorPresentation>()
  if (!reader.canReadPrivate) return cards
  for (const { blocks, msg } of entries) {
    for (const tool of blocks.toolBlocks) {
      if (tool.inferredName) continue
      const cached = tool.executionId ? results[tool.executionId] : undefined
      const tone = toolStatusMeta(tool.status).tone
      if (tone === 'bad') continue
      if (!cached && (msg.deliveryState === 'Streaming' || tool.tracePreview || tone !== 'ok')) continue
      const presentation = connectorPresentation(tool.name, tool.args, cached?.displayContent ?? tool.result ?? '', cached,
        keeperName, tool.executionId, epoch, reader.isAdmin)
      if (presentation) cards.set(tool, presentation)
    }
  }
  return cards
}

/**
 * The executions to read without a click: every card the user opened, and with
 * `tools: full` the latest open ones. A reply whose tools still run opens its
 * group, and `openGroup` keeps it open after they end.
 */
export function toolResultsToRead(
  items: readonly TranscriptDisplayItem[],
  view: {
    readonly mode: ChatBlockPrefs['tools']
    readonly cards: Readonly<Record<string, boolean>>
    readonly reader: ToolReader
    readonly isGroupOpen: (key: string, tools: readonly ChatToolBlock[]) => boolean
    readonly openGroup: (key: string) => void
  },
): readonly string[] {
  if (view.mode === 'hidden') return []
  const openedByUser: string[] = []
  const openByMode: string[] = []
  const collect = (tools: readonly ChatToolBlock[], messageId: string) => {
    tools.forEach((tool, index) => {
      const id = tool.executionId?.trim()
      if (!id) return
      const opened = view.cards[toolCardKey(messageId, tool, index)] ?? view.cards[executionKey(id)]
      if (!needsOriginal(tool, view.reader) && !(opened === true && readOnOpen(tool))) return
      if (opened === true) {
        openedByUser.push(id)
      } else if (view.mode === 'full' && opened !== false) {
        openByMode.push(id)
      }
    })
  }

  for (const item of items) {
    if (item.kind === 'tool_group') {
      if (item.toolBlocks.length === 1 || view.isGroupOpen(item.id, item.toolBlocks)) {
        for (const { blocks, msg } of item.entries) collect(blocks.toolBlocks, msg.id)
      }
      continue
    }
    const { msg, blocks } = item.entry
    const key = turnToolsKey(msg.id)
    if (blocks.toolBlocks.some(isToolInFlight)) view.openGroup(key)
    if (blocks.toolBlocks.length > 1 && !view.isGroupOpen(key, blocks.toolBlocks)) continue
    collect(blocks.toolBlocks, msg.id)
  }
  return Array.from(new Set([...openedByUser, ...openByMode.slice(-MAX_AUTO_READ_RESULTS)]))
}
