/**
 * A turn that was stopped or failed leaves no stored answer, only a row that says how the request ended. What the turn
 * had said by then is on the screen that heard it, and in the request's journal. The TUI reads the same rows back
 * (`Fleet_transcript_view.cut_reply_rows`).
 */

import { isFollowedReplyId } from './chat-operations'
import { endedOperationId } from './chat-receipts'
import type { ChatTranscriptEntry } from './types'

type Entries = readonly ChatTranscriptEntry[]

/** The row ends a request without an answer. */
function isUnanswered(row: ChatTranscriptEntry): boolean {
  return row.role === 'request_failure' || row.stoppedTurn === true || row.hasLastWords === true
}

/**
 * The requests whose words are among the rows, in a stored answer or in the reply that this screen draws in its place.
 * One that was answered but not delivered has a row of each kind.
 */
function toldOperations(rows: Entries): Set<string> {
  return new Set(rows.flatMap((row) => {
    if (row.role !== 'assistant') return []
    if (row.deliveryProvenance === undefined) return row.replyOperationId ?? row.operationId ?? []
    return isUnanswered(row) ? [] : endedOperationId(row) ?? []
  }))
}

/** The row with what the turn had said, and why it ended under it. The turn's calls have rows of their own. */
export function withWords(
  row: ChatTranscriptEntry,
  words: Pick<ChatTranscriptEntry, 'content' | 'thinking' | 'retainedImages' | 'turnRef'>,
): ChatTranscriptEntry {
  return {
    ...row,
    role: 'assistant',
    content: words.content,
    thinking: words.thinking ?? row.thinking,
    retainedImages: row.retainedImages ?? words.retainedImages,
    turnRef: row.turnRef ?? words.turnRef,
    hasLastWords: true,
    errorDetail: row.role === 'request_failure' ? row.content : row.errorDetail,
  }
}

/** This screen heard the turn to its end. Of a reply that it followed from the middle or lost, it has a part. */
function isHeardWhole(reply: ChatTranscriptEntry): boolean {
  return !isFollowedReplyId(reply.id) && !reply.cutStream
    && (reply.stoppedTurn === true || reply.deliveryState === 'Failed')
}

/** The rows just read, with the words this screen has for them. A row keeps them each time the page is read again. */
export function keepWordsSoFar(read: Entries, shown: Entries): Entries {
  if (!read.some(isUnanswered)) return read
  const told = toldOperations(read)
  return read.map((row) => {
    if (!isUnanswered(row)) return row
    const operationId = endedOperationId(row)
    const drawn = shown.find((entry) => entry.id === row.id)
    if (drawn || operationId === undefined || told.has(operationId)) return drawn ?? row
    told.add(operationId)
    // One run can answer several requests. Its words go with the request it ran as.
    const reply = shown.find((entry) => entry.role === 'assistant' && entry.deliveryProvenance === undefined
      && (entry.replyOperationId ?? entry.operationId) === operationId)
    return reply?.content.trim() ? { ...withWords(row, reply), areWordsSettled: isHeardWhole(reply) } : row
  })
}

/**
 * The rows whose words, or the rest of them, only the journal has. A request can leave two rows without an answer: its
 * words stay with the one that has some, or go with the first.
 */
export function lostReplies(rows: Entries): readonly { readonly rowId: string; readonly operationId: string }[] {
  const told = toldOperations(rows)
  const unanswered = rows.filter(isUnanswered)
  return [...unanswered.filter((row) => row.hasLastWords), ...unanswered].flatMap((row) => {
    const operationId = endedOperationId(row)
    if (operationId === undefined || told.has(operationId)) return []
    told.add(operationId)
    return row.areWordsSettled ? [] : [{ rowId: row.id, operationId }]
  })
}
