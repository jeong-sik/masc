/** How each tool event of a live reply changes the reply's list of tool calls. */

import { dedupeAttachments, type AttachmentRef } from '../../api/attachments'
import { upsertStreamToolCall } from './chat-blocks'
import type { StreamKeeperChatCallbacks } from './chat-stream-frames'
import type { ChatToolBlock } from './types'

type Tools = readonly ChatToolBlock[]
type EventInfo<K extends keyof StreamKeeperChatCallbacks> = Parameters<NonNullable<StreamKeeperChatCallbacks[K]>>[0]

/** The call runs, or waits for its result or for an approval. */
export function isToolInFlight(tool: ChatToolBlock): boolean {
  return tool.status === 'running' || tool.status === 'awaiting_result' || tool.status === 'awaiting_approval'
}

/** A tool still open when its run ends, finished or cancelled: it completed
 *  if it has a result, else the run left it interrupted. A continuation that
 *  waited for gate approval and was cancelled in the queue ends here too, so
 *  its tool stops offering the approval. */
export function settleToolAtRunEnd(tool: ChatToolBlock): ChatToolBlock {
  return isToolInFlight(tool)
    ? {
        ...tool,
        status: tool.executionId || tool.result !== undefined ? 'completed' : 'interrupted',
        progressLabel: undefined,
      }
    : tool
}

/** A tool still open when its run fails, failed with it. */
export function settleToolAtRunError(tool: ChatToolBlock): ChatToolBlock {
  return isToolInFlight(tool) ? { ...tool, status: 'error' } : tool
}

export function toolStarted(tools: Tools, name: string, toolCallId: string | undefined, streamKey: string): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({
      ...cur,
      id: toolCallId ?? cur.id,
      streamKey: cur.streamKey ?? streamKey,
      name,
      status: 'running',
    }),
    () => ({ id: toolCallId, streamKey, name, status: 'running' }),
  )
}

export function toolAdmitted(tools: Tools, name: string, toolCallId: string | undefined, streamKey: string): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({
      ...cur,
      id: toolCallId ?? cur.id,
      streamKey: cur.streamKey ?? streamKey,
      name,
    }),
  )
}

export function toolArgsAppended(tools: Tools, toolCallId: string | undefined, delta: string, streamKey: string): Tools {
  return upsertStreamToolCall(tools, { toolCallId, streamKey }, (cur) => ({ ...cur, args: (cur.args ?? '') + delta }))
}

export function toolArgsReplaced(tools: Tools, toolCallId: string | undefined, args: string, streamKey: string): Tools {
  return upsertStreamToolCall(tools, { toolCallId, streamKey }, (cur) => ({ ...cur, args }))
}

export function toolCallSent(tools: Tools, toolCallId: string | undefined, streamKey: string): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({ ...cur, status: cur.status === 'running' ? 'awaiting_result' : cur.status }),
  )
}

export function toolResultReady(
  tools: Tools,
  { executionId, toolCallId, streamKey, isError }: EventInfo<'onToolResultReady'>,
): Tools {
  const status = isError === true
    ? 'error'
    : isError === false
      ? 'completed'
      : 'result_ready'
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({ ...cur, executionId, status: cur.status === 'error' ? 'error' : status }),
    () => ({ id: toolCallId, streamKey, executionId, name: 'tool', status }),
  )
}

export function toolAttachmentReceived(tools: Tools, toolCallId: string, attachment: AttachmentRef): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId },
    (cur) => ({ ...cur, attachments: dedupeAttachments([...(cur.attachments ?? []), attachment]) }),
  )
}

export function toolQuarantined(tools: Tools, streamKey: string): Tools {
  return tools.map((tool) => (tool.streamKey === streamKey ? { ...tool, status: 'error' } : tool))
}

export function nativeToolProgressed(
  tools: Tools,
  { toolName, toolCallId, streamKey, progressLabel }: EventInfo<'onNativeToolProgress'>,
): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({ ...cur, name: toolName ?? cur.name, progressLabel }),
    () => ({ id: toolCallId, streamKey, name: toolName ?? 'native_tool', status: 'running', progressLabel }),
  )
}

export function nativeToolEnded(
  tools: Tools,
  { toolName, toolCallId, streamKey, status, summary }: EventInfo<'onNativeToolEnd'>,
): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({
      ...cur,
      name: toolName ?? cur.name,
      status,
      progressLabel: summary ?? cur.progressLabel,
    }),
    () => ({ id: toolCallId, streamKey, name: toolName ?? 'native_tool', status, progressLabel: summary }),
  )
}

/** The row of an approval: the call's own, or for a call without an id a row
 *  that the approval names. */
function approvalRow({ approvalId, toolCallId }: { readonly approvalId: string; readonly toolCallId?: string }) {
  return toolCallId ? { toolCallId } : { streamKey: `approval:${approvalId}` }
}

export function toolApprovalRequested(tools: Tools, request: EventInfo<'onToolApprovalRequested'>): Tools {
  const { toolCallId, toolName, args, question, because } = request
  const progressLabel = question ?? because ?? '운영자 승인 대기 중'
  const row = approvalRow(request)
  return upsertStreamToolCall(
    tools,
    row,
    (cur) => ({
      ...cur,
      name: toolName,
      args: args ?? cur.args,
      status: 'awaiting_approval',
      progressLabel,
    }),
    () => ({ id: toolCallId, streamKey: row.streamKey, name: toolName, args, status: 'awaiting_approval', progressLabel }),
  )
}

export function toolApprovalSettled(tools: Tools, settled: EventInfo<'onToolApprovalSettled'>): Tools {
  const { outcome } = settled
  const status = outcome === 'approve' || outcome === 'remembered_approve' ? 'running' : 'error'
  return upsertStreamToolCall(tools, approvalRow(settled), (cur) => ({ ...cur, status, progressLabel: outcome }))
}
