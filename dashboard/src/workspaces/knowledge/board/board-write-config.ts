import { useMutation } from 'react-relay'
import { commitMutation, type GraphQLTaggedNode, type MutationParameters } from 'relay-runtime'
import type { AddBoardCommentInput } from '../../../__generated__/BoardCommentWriteMutation.graphql'
import type { BoardVoteDirection } from '../../../__generated__/BoardVotesCastMutation.graphql'
import { isCount, isNonBlank, isRecord, isStringArray } from '../../../lib/type-guards'

type Change =
  | { field: 'addBoardComment'; input: AddBoardCommentInput }
  | { field: 'closeBoardPost'; id: string; summary: string; successor: string | null }
  | { field: 'reopenBoardPost'; id: string }
  | { field: 'editBoardPost'; id: string }
  | { field: 'deleteBoardPost'; id: string }
  | { field: 'setBoardPostPinned'; id: string; pinned: boolean }
  | { field: 'castBoardVote'; id: string; direction: BoardVoteDirection }
  | { field: 'toggleBoardReaction'; id: string; emoji: string; reacted: boolean }

function matchesReactions(entry: Record<string, unknown>, emoji: string, reacted: boolean): boolean {
  if (!isStringArray(entry.supportedReactionEmojis) || !Array.isArray(entry.reactions)) return false
  const seen = new Set<string>()
  let current = false
  for (const reaction of entry.reactions as unknown[]) {
    if (!isRecord(reaction) || !isNonBlank(reaction.emoji) || seen.has(reaction.emoji)
      || !isCount(reaction.count) || typeof reaction.reacted !== 'boolean'
      || (reaction.reacted && reaction.count === 0)) return false
    seen.add(reaction.emoji)
    if (reaction.emoji === emoji) current = reaction.reacted
  }
  // The Board omits an emoji when its last reaction is removed.
  return current === reacted
}

function matchesComment(raw: unknown, input: AddBoardCommentInput): boolean {
  if (!isRecord(raw) || !isNonBlank(raw.id) || !isNonBlank(raw.commentId)
    || !isRecord(raw.post) || raw.post.id !== input.postId || !isCount(raw.post.replyCount)
    || raw.content !== input.content || !Array.isArray(raw.attachments)) return false
  if (input.parentId == null ? raw.parent !== null
    : !isRecord(raw.parent) || raw.parent.id !== input.parentId) return false
  const ids = [...new Set(input.attachmentIds ?? [])]
  return ids.length === raw.attachments.length && raw.attachments.every((item: unknown, index) =>
    isRecord(item) && item.attachmentId === ids[index])
}

function matches(answer: Record<string, unknown>, change: Change): boolean {
  if (answer.__typename === 'BoardWriteFailed') return isNonBlank(answer.detail)
  if (change.field === 'addBoardComment') {
    return answer.__typename === 'BoardCommentAdded' && matchesComment(answer.comment, change.input)
  }
  if (change.field === 'editBoardPost') {
    return answer.__typename === 'BoardPostEdited' && isRecord(answer.post)
      && answer.post.id === change.id && isStringArray(answer.unresolvedRecipients)
  }
  if (change.field === 'deleteBoardPost') {
    if (answer.__typename === 'BoardPostDeleted') return answer.deletedId === change.id
    // The pending result aliases deletedId to goneId. Null leaves the row in place.
    return answer.__typename === 'BoardPostDeletionPending' && isNonBlank(answer.detail)
      && (answer.goneId === null || answer.goneId === change.id)
  }
  const entry = answer.entry
  if (answer.__typename !== 'BoardEntryWritten' || !isRecord(entry) || entry.id !== change.id
    || (entry.__typename !== 'BoardPost' && entry.__typename !== 'BoardComment')) return false
  switch (change.field) {
    case 'closeBoardPost':
      return entry.__typename === 'BoardPost' && isRecord(entry.closed)
        && entry.closed.summary === change.summary
        && (change.successor === null ? entry.successor === null
          : isRecord(entry.successor) && entry.successor.postId === change.successor)
    case 'reopenBoardPost':
      return entry.__typename === 'BoardPost' && entry.closed === null && entry.successor === null
    case 'setBoardPostPinned':
      return entry.__typename === 'BoardPost' && entry.pinned === change.pinned
    case 'castBoardVote':
      return entry.currentVote === change.direction && Number.isSafeInteger(entry.votes)
    case 'toggleBoardReaction':
      return matchesReactions(entry, change.emoji, change.reacted)
  }
}

/** Check the network payload before Relay normalizes a row or applies @deleteEdge.
 * A write may have taken effect even when the server cannot read back its entry. */
function boardWriteConfig(change: Change) {
  const refusal = (data: unknown) => {
    const result = isRecord(data) ? data[change.field] : null
    if (isRecord(result) && matches(result, change)) return null
    if (isRecord(result) && result.__typename === 'BoardEntryWritten' && result.entry === null) {
      return '게시판에 반영했지만 변경된 항목을 읽지 못했습니다. 다시 읽은 내용을 확인하세요.'
    }
    return '요청한 항목의 변경 결과를 확인하지 못했습니다. 다시 읽은 내용을 확인하세요.'
  }
  return { metadata: { refusal } }
}

export function useBoardMutation<T extends MutationParameters>(
  mutation: GraphQLTaggedNode,
  expectation: (variables: T['variables']) => Change,
) {
  return useMutation<T>(mutation, (environment, config) =>
    commitMutation<T>(environment, {
      ...config,
      cacheConfig: boardWriteConfig(expectation(config.variables)),
    }),
  )
}
