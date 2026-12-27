import { graphql, useFragment } from 'react-relay'
import type { BoardAuthorKarma_entry$key } from '../../../__generated__/BoardAuthorKarma_entry.graphql'
import { unreadBoardNote } from '../../../lib/board-sources'
import { html } from '../../../lib/html'

const karmaFragment = graphql`
  fragment BoardAuthorKarma_entry on BoardEntry {
    authorKarma
    unreadableKarmaSources
  }
`

export function BoardAuthorKarma({ entry }: { readonly entry: BoardAuthorKarma_entry$key }) {
  const { authorKarma, unreadableKarmaSources } = useFragment(karmaFragment, entry)
  const missing = unreadBoardNote(unreadableKarmaSources)
  if (missing !== null) {
    return html`<span className="kn-badge kn-badge--idle" title=${missing}>추천 합계 확인 불가</span>`
  }
  return html`
    <data className="kn-badge tnum" value=${authorKarma}
      title="내가 읽을 수 있는 글과 댓글에서 이 작성자가 받은 추천 수(Karma)">받은 추천 ${authorKarma}</data>
  `
}
