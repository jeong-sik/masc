/** The emoji under a post or a comment. Those nobody has used wait behind one button. */

import { useEffect, useRef, useState } from 'react'
import { graphql, useFragment, useMutation } from 'react-relay'
import type { BoardReactionsToggleMutation } from '../../../__generated__/BoardReactionsToggleMutation.graphql'
import type { BoardReactions_entry$key } from '../../../__generated__/BoardReactions_entry.graphql'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { hasOpenModalDialog } from '../../../lib/list-keyboard-shortcuts'
import { useBoardWriteFeedback } from './board-entry-write'
import { boardWriteConfig } from './board-write-config'

const reactionsFragment = graphql`
  fragment BoardReactions_entry on BoardEntry {
    id
    reactions {
      emoji
      count
      reacted
    }
    supportedReactionEmojis
  }
`

const toggleMutation = graphql`
  mutation BoardReactionsToggleMutation($input: ToggleBoardReactionInput!) {
    toggleBoardReaction(input: $input) {
      ...BoardEntryWrite_result
      ... on BoardEntryWritten {
        entry {
          ...BoardReactions_entry
        }
      }
    }
  }
`

export function BoardReactions(props: { readonly entry: BoardReactions_entry$key; readonly canReact: boolean }) {
  const { id, reactions, supportedReactionEmojis } = useFragment(reactionsFragment, props.entry)
  const [commit, toggling] = useMutation<BoardReactionsToggleMutation>(toggleMutation)
  const { tellError, tellRefusal, confirmedThread } = useBoardWriteFeedback()
  const [picking, setPicking] = useState(false)
  const bar = useRef<HTMLDivElement>(null)
  const opener = useRef<HTMLButtonElement>(null)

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

  const toggle = (emoji: string) => {
    setPicking(false)
    const failure = `${emoji} 반응 변경 실패`
    commit({
      variables: { input: { targetId: id, emoji } },
      cacheConfig: boardWriteConfig({
        field: 'toggleBoardReaction', id, emoji,
        reacted: !reactions.some(reaction => reaction.emoji === emoji && reaction.reacted),
      }),
      onError: (error) => tellError(`${emoji} 반응 변경 확인 필요`, error),
      onCompleted: ({ toggleBoardReaction }) => tellRefusal(failure, toggleBoardReaction),
    })
  }
  const used = reactions.filter(({ count }) => count > 0)
  const unused = supportedReactionEmojis.filter((emoji) => !used.some((reaction) => reaction.emoji === emoji))
  const canAdd = props.canReact && unused.length > 0
  return html`
    <div ref=${bar} className="kn-reactions">
      ${used.map(({ emoji, count, reacted }) => html`
        <button
          key=${emoji}
          type="button"
          className="btn-ghost btn-sm"
          aria-pressed=${reacted}
          disabled=${!confirmedThread || toggling || !props.canReact}
          onClick=${() => toggle(emoji)}
        ><span>${emoji}</span> <span className="tnum">${count}</span></button>
      `)}
      ${canAdd && html`
        <button
          ref=${opener}
          type="button"
          className="btn-ghost btn-sm"
          aria-label="반응 추가"
          aria-expanded=${picking}
          disabled=${!confirmedThread || toggling}
          onClick=${() => setPicking(!picking)}
        >+☺</button>
      `}
      ${canAdd && picking && html`
        <div className="kn-react-picker" role="group" aria-label="이모지 선택">
          ${unused.map((emoji) => html`
            <button key=${emoji} type="button" className="btn-ghost btn-sm" disabled=${!confirmedThread || toggling} onClick=${() => toggle(emoji)}>${emoji}</button>
          `)}
        </div>
      `}
    </div>
  `
}
