import { isSecretJsonValue, proseHoldsSecret } from '../../components/primitives/structured-payload'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { receiptLines } from './connector-message-data'
import { readReceiptText } from './connector-message-source'
import type { ConnectorItem } from './connector-model'
import { connectorPresentation } from './connector-recorded'
import { connectorOperation } from './connector-results'
import type { TimelineCall, TimelineRow } from './connector-timeline-model'
import { isTenantChannel } from './external-activity'
import { fetchKeeperToolResultApi } from './keeper-tool-result-read'
import {
  applyToolResultPage, fetchToolResultContinuation, readStoredOriginal, TOOL_RESULT_MAX_PAGES_PER_BURST, TOOL_RESULT_PAGE_BYTES,
  type ToolResultRead,
} from './tool-result-state'

export interface Quote {
  readonly text: string
  readonly sourceId?: string
}

export interface QuoteSource {
  readonly label: '메시지 본문' | '결과 요약'
  readonly identity: string
  readonly read: (signal: AbortSignal) => Promise<Quote | null>
}

function checked(text?: string | null, sourceId?: string): Quote | null {
  if (!text?.trim() || isSecretJsonValue(text) || proseHoldsSecret(text)) return null
  return { text, sourceId }
}

// Only fields on a decoded result card. Never serialize a tool input, a
// search index, an original, a comment tree, file metadata or a link.
function summary({ kind, title, metadata, excerpt }: ConnectorItem) {
  switch (kind) {
    case 'log': return [metadata.updated, metadata.level, title, excerpt]
    case 'issue': case 'pull_request': case 'task': case 'alert': case 'deployment':
      return [title, metadata.status, metadata.updated]
    case 'mail': return [title, metadata.updated]
    case 'event': return [title, metadata.start, metadata.end]
    default: return null
  }
}

const read: ToolResultRead = (keeper, execution, bytes, signal, options) =>
  fetchKeeperToolResultApi(keeper, execution, bytes, signal, { ...options, cache: 'no-store' })

async function readSummary(row: TimelineCall, executionId: string, signal: AbortSignal): Promise<Quote | null> {
  const keeperName = row.source.name
  const { tool, input } = row.entry
  const epoch = currentSessionEpoch()
  const isCurrent = () => !signal.aborted && isEpochCurrent(epoch) && canAccessAdmin(authSession.peek())
  if (!isCurrent()) return null
  const first = await read(keeperName, executionId, TOOL_RESULT_PAGE_BYTES, signal)
  if (!first.ok || !isCurrent()) return null
  const recorded = applyToolResultPage(undefined, first.value)
  if (recorded.status !== 'loaded' || recorded.isError || recorded.isBinary) return null
  const initialState = await readStoredOriginal({ keeperName, executionId, signal, recorded, read })
  if (!isCurrent() || initialState.storedError) return null
  const state = await fetchToolResultContinuation({ keeperName, executionId, signal, initialState, read,
    isCurrent, onUpdate: () => {}, maxPages: TOOL_RESULT_MAX_PAGES_PER_BURST })
  if (!isCurrent() || !state.eof || state.loadMoreError || state.sourceChanged) return null
  const presentation = connectorPresentation(tool, input, state.displayContent ?? '', state, keeperName, executionId, epoch, false)
  const result = presentation?.result
  if (presentation?.view?.omitted || result?.kind !== 'list' || result.service !== row.connection.providerId
    || result.truncated || result.page?.incomplete || !result.items.length) return null
  const lines: string[] = []
  for (const item of result.items) {
    const fields = summary(item)
    if (!fields) return null
    lines.push(receiptLines(fields.filter(Boolean).join(' · ')))
  }
  return checked(lines.join('\n'), state.sourceId)
}

// The source is kept apart from Evidence, which can live as long as the chat.
// Creating a source never performs I/O. Both reads go through the same scope
// and identity checks as the corresponding message or result inspector.
export function quoteSource(row: TimelineRow, personal: boolean, admin: boolean): QuoteSource | null {
  if (row.flow === 'in' || row.flow === 'out') {
    const r = row.receipt
    if (r.service === 'webhook' || !isTenantChannel(r.service) || !r.tenantId || r.message?.status !== 'shown') return null
    const m = r.message
    return {
      label: '메시지 본문',
      identity: JSON.stringify([personal, r.id, r.keeper, r.ts, r.service, r.tenantId, r.label,
        r.kind, m.context?.kind, m.context?.id, m.writer, m.authorId, m.truncated, m.text]),
      read: async signal => {
        const result = await readReceiptText(r, personal, signal)
        return result.ok ? checked(result.value) : null
      },
    }
  }
  if (row.flow !== 'tool' || row.summary || !admin || row.outcome !== 'succeeded') return null
  const entry = row.entry
  const executionId = entry.execution_id
  if (entry.record_kind !== 'tool_call' || !executionId?.trim() || entry.keeper !== row.source.name) return null
  const op = connectorOperation(entry.tool, entry.input)
  if (!op || op.template.service !== row.connection.providerId) return null
  return {
    label: '결과 요약', identity: JSON.stringify([row.id, op.template.service, op.key]),
    read: signal => readSummary(row, executionId, signal),
  }
}
