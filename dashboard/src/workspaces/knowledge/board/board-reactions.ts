/** The emoji under a post or a comment. Those nobody has used wait behind one button. */

import { useEffect, useRef, useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import { useBoardMutation } from './board-write-config'
import type { BoardReactionsSetMutation } from '../../../__generated__/BoardReactionsSetMutation.graphql'
import type { BoardReactions_entry$key } from '../../../__generated__/BoardReactions_entry.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { hasOpenModalDialog } from '../../../lib/list-keyboard-shortcuts'
import { useBoardWriteFeedback } from './board-entry-write'
import {
  classifyBoardMutationError,
  isBoardEntryTypename,
  nextOptimisticReactions,
} from './board-optimistic'

const reactionsFragment = graphql`
  fragment BoardReactions_entry on BoardEntry {
    __typename
    id
    reactions {
      emoji
      count
      reacted
    }
    supportedReactionEmojis
  }
`

const setMutation = graphql`
  mutation BoardReactionsSetMutation($input: SetBoardReactionInput!) @raw_response_type {
    setBoardReaction(input: $input) {
      ...BoardEntryWrite_result
      ... on BoardEntryWritten {
        entry {
          ...BoardReactions_entry
        }
      }
    }
  }
`

interface ReconcilingReaction {
  readonly emoji: string
  readonly desiredActive: boolean
  readonly awaitingReread: boolean
}

export function BoardReactions(props: { readonly entry: BoardReactions_entry$key; readonly canReact: boolean }) {
  const { __typename, id, reactions, supportedReactionEmojis } = useFragment(reactionsFragment, props.entry)
  const [commit, setting] = useBoardMutation<BoardReactionsSetMutation>(setMutation, ({ input }) => ({
    field: 'setBoardReaction', id: input.targetId, emoji: input.emoji, active: input.active,
  }))
  const { tellFailureAt, tellRefusalAt, tellUncertainError, confirmedThread } = useBoardWriteFeedback()
  const [picking, setPicking] = useState(false)
  const [reconciling, setReconciling] = useState<ReconcilingReaction | null>(null)
  const [entryId, setEntryId] = useState(id)
  if (entryId !== id) {
    setEntryId(id)
    if (reconciling !== null) setReconciling(null)
  }
  const isReconciling = reconciling !== null && (reconciling.awaitingReread || !confirmedThread)
  const bar = useRef<HTMLDivElement>(null)
  const opener = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    if (reconciling !== null && !reconciling.awaitingReread && confirmedThread) {
      setReconciling(null)
    }
  }, [reconciling, confirmedThread])

  useEffect(() => {
    if (!picking) return undefined
    const onPress = (event: MouseEvent) => {
      if (event.target instanceof Node && !bar.current?.contains(event.target)) setPicking(false)
    }
    const onKeyDown = (event: KeyboardEvent) => {
      if (!isDismissEscape(event) || hasOpenModalDialog()) return
      event.preventDefault()
      event.stopPropagation()
      setPicking(false)
      opener.current?.focus()
    }
    document.addEventListener('mousedown', onPress)
    document.addEventListener('keydown', onKeyDown)
    return () => {
      document.removeEventListener('mousedown', onPress)
      document.removeEventListener('keydown', onKeyDown)
    }
  }, [picking])

  if (!reactions) return html`<div className="kn-reactions"><span className="dtable-absent">반응을 읽지 못했습니다.</span></div>`

  const applyReaction = (emoji: string, active: boolean) => {
    if (!confirmedThread || setting || isReconciling) return
    setPicking(false)
    const startEpoch = currentSessionEpoch()
    const failure = `${emoji} 반응 변경 실패`
    const optimisticResponse = isBoardEntryTypename(__typename)
      ? {
          setBoardReaction: {
            __typename: 'BoardEntryWritten' as const,
            __isBoardEntryWriteResult: 'BoardEntryWritten' as const,
            entry: {
              __typename,
              __isBoardEntry: __typename,
              id,
              reactions: nextOptimisticReactions(reactions, supportedReactionEmojis, emoji, active),
              supportedReactionEmojis: [...supportedReactionEmojis],
            },
          },
        }
      : undefined
    commit({
      variables: { input: { targetId: id, emoji, active } },
      optimisticResponse,
      onError: (error) => {
        const outcome = classifyBoardMutationError(error, startEpoch)
        if (outcome.kind === 'stale') return
        if (outcome.kind === 'confirmed_rejection') {
          tellFailureAt(startEpoch, failure, outcome.error.message)
          return
        }
        setReconciling({ emoji, desiredActive: active, awaitingReread: true })
        void tellUncertainError(startEpoch, `${emoji} 반응 변경 확인 필요`, outcome.error).finally(() => {
          if (!isEpochCurrent(startEpoch)) return
          setReconciling((current) => current ? { ...current, awaitingReread: false } : null)
        })
      },
      onCompleted: ({ setBoardReaction }) => {
        if (!isEpochCurrent(startEpoch)) return
        tellRefusalAt(startEpoch, failure, setBoardReaction)
      },
    })
  }
  const used = reactions.filter(({ count }) => count > 0)
  const pendingNewEmoji = isReconciling && !used.some((reaction) => reaction.emoji === reconciling.emoji)
    ? reconciling.emoji
    : null
  const unused = supportedReactionEmojis.filter((emoji) =>
    !used.some((reaction) => reaction.emoji === emoji) && emoji !== pendingNewEmoji)
  const canAdd = props.canReact && unused.length > 0
  const locked = !confirmedThread || setting || isReconciling
  return html`
    <div ref=${bar} className="kn-reactions" data-reconciling=${isReconciling ? 'true' : undefined}>
      ${used.map(({ emoji, count, reacted }) => {
        const isThisReconciling = isReconciling && reconciling.emoji === emoji
        return html`
          <button
            key=${emoji}
            type="button"
            className="btn-ghost btn-sm"
            aria-pressed=${isThisReconciling ? 'mixed' : reacted}
            aria-busy=${isThisReconciling || undefined}
            data-reconciling=${isThisReconciling ? 'true' : undefined}
            disabled=${locked || !props.canReact}
            onClick=${() => applyReaction(emoji, !reacted)}
          ><span>${emoji}</span> ${isThisReconciling
            ? html`<span className="dtable-absent" role="status">확인 중</span>`
            : html`<span className="tnum">${count}</span>`}</button>
        `
      })}
      ${pendingNewEmoji !== null && html`
        <button
          key=${pendingNewEmoji}
          type="button"
          className="btn-ghost btn-sm"
          aria-pressed="mixed"
          aria-busy="true"
          data-reconciling="true"
          disabled=${true}
        ><span>${pendingNewEmoji}</span> <span className="dtable-absent" role="status">확인 중</span></button>
      `}
      ${canAdd && html`
        <button
          ref=${opener}
          type="button"
          className="btn-ghost btn-sm"
          aria-label="반응 추가"
          aria-expanded=${picking}
          disabled=${locked}
          onClick=${() => setPicking(!picking)}
        >+☺</button>
      `}
      ${canAdd && picking && html`
        <div className="kn-react-picker" role="group" aria-label="이모지 선택">
          ${unused.map((emoji) => html`
            <button key=${emoji} type="button" className="btn-ghost btn-sm" disabled=${locked} onClick=${() => applyReaction(emoji, true)}>${emoji}</button>
          `)}
        </div>
      `}
    </div>
  `
}
