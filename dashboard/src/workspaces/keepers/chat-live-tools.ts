/** How each tool event of a live reply changes the reply's list of tool calls. */

import { dedupeAttachments, type AttachmentRef } from '../../api/attachments'
import { randomUuid } from '../../lib/uuid'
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

export function toolStarted(tools: Tools, name: string, toolCallId?: string, streamKey?: string): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({
      ...cur,
      id: toolCallId ?? cur.id,
      streamKey: cur.streamKey ?? streamKey,
      name: name || cur.name,
      status: 'running',
    }),
    () => ({ id: toolCallId, streamKey, name, status: 'running' }),
  )
}

export function toolAdmitted(tools: Tools, name: string, toolCallId?: string, streamKey?: string): Tools {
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

export function toolArgsAppended(tools: Tools, toolCallId: string, delta: string, streamKey?: string): Tools {
  return upsertStreamToolCall(tools, { toolCallId, streamKey }, (cur) => ({ ...cur, args: (cur.args ?? '') + delta }))
}

export function toolArgsReplaced(tools: Tools, toolCallId: string, args: string, streamKey?: string): Tools {
  return upsertStreamToolCall(tools, { toolCallId, streamKey }, (cur) => ({ ...cur, args }))
}

export function toolCallSent(tools: Tools, toolCallId?: string, streamKey?: string): Tools {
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

export function toolResultReceived(tools: Tools, toolCallId: string, result: string, streamKey?: string): Tools {
  return upsertStreamToolCall(
    tools,
    { toolCallId, streamKey },
    (cur) => ({ ...cur, result, status: cur.status === 'error' ? 'error' : 'completed' }),
    () => ({ id: toolCallId || undefined, streamKey, name: 'tool', result, status: 'completed' }),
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

export function toolApprovalRequested(
  tools: Tools,
  { toolCallId, toolName, args, question, because }: EventInfo<'onToolApprovalRequested'>,
): Tools {
  const progressLabel = question ?? because ?? '운영자 승인 대기 중'
  const id = toolCallId.trim()
  // A request without a call id gets a card of its own.
  const streamKey = id ? undefined : `approval:${randomUuid()}`
  return upsertStreamToolCall(
    tools,
    id ? { toolCallId: id } : { streamKey },
    (cur) => ({
      ...cur,
      name: toolName || cur.name,
      args: args ?? cur.args,
      status: 'awaiting_approval',
      progressLabel,
    }),
    () => ({ id: id || undefined, streamKey, name: toolName, args, status: 'awaiting_approval', progressLabel }),
  )
}

/** The latest waiting call by that name, else the latest waiting call. */
function awaitingApprovalIndex(tools: Tools, toolName: string | undefined): number {
  let latest = -1
  for (let i = tools.length - 1; i >= 0; i -= 1) {
    const cur = tools[i]!
    if (cur.status !== 'awaiting_approval') continue
    if (!toolName || cur.name === toolName) return i
    if (latest < 0) latest = i
  }
  return latest
}

export function toolApprovalSettled(
  tools: Tools,
  { toolCallId, toolName, outcome }: EventInfo<'onToolApprovalSettled'>,
): Tools {
  const word = outcome.trim().toLowerCase()
  const status = word === 'approve' || word === 'remembered_approve' ? 'running' : 'error'
  const settle = (cur: ChatToolBlock): ChatToolBlock => ({ ...cur, status, progressLabel: outcome })
  const id = toolCallId.trim()
  if (id) return upsertStreamToolCall(tools, { toolCallId: id }, settle)
  const index = awaitingApprovalIndex(tools, toolName)
  return index < 0 ? tools : tools.map((tool, i) => (i === index ? settle(tool) : tool))
}
