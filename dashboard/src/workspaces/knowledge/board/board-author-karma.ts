import { graphql, readInlineData } from 'relay-runtime'
import type { BoardAuthorKarma_entry$key } from '../../../__generated__/BoardAuthorKarma_entry.graphql'
import type { ApiError } from '../../../core/transport'
import { unreadBoardNote } from '../../../lib/board-sources'
import { html } from '../../../lib/html'

const karmaFragment = graphql`
  fragment BoardAuthorKarma_entry on BoardEntry @inline {
    authorKarma
    unreadableKarmaSources
  }
`

export type AuthorKarma =
  | { readonly kind: 'pending' }
  | { readonly kind: 'known'; readonly value: number }
  | { readonly kind: 'unavailable'; readonly reason: string }

export function karmaOf(entry: BoardAuthorKarma_entry$key, failure: ApiError | null): AuthorKarma {
  if (failure !== null) return { kind: 'unavailable', reason: failure.message }
  const { authorKarma, unreadableKarmaSources } = readInlineData(karmaFragment, entry)
  const missing = unreadBoardNote(unreadableKarmaSources)
  return missing === null ? { kind: 'known', value: authorKarma } : { kind: 'unavailable', reason: missing }
}

export function BoardAuthorKarma({ total }: { readonly total: AuthorKarma }) {
  if (total.kind === 'pending') return null
  if (total.kind === 'unavailable') {
    return html`
      <details className="min-w-0 max-w-full [overflow-wrap:anywhere]">
        <summary className="cursor-pointer underline decoration-dotted underline-offset-2">추천 합계 확인 불가</summary>
        <p>${total.reason}</p>
      </details>
    `
  }
  return html`
    <data className="kn-badge tnum" value=${total.value}
      title="내가 읽을 수 있는 글과 댓글에서 이 작성자가 받은 추천 수(Karma)">받은 추천 ${total.value}</data>
  `
}
