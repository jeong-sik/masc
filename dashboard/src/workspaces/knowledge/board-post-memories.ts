import './board-post-memories.css'
import { graphql } from 'relay-runtime'
import { useEffect } from 'react'
import type {
  BoardPostMemoriesQuery,
  BoardPostMemoriesQuery$data,
} from '../../__generated__/BoardPostMemoriesQuery.graphql'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { sessionEpoch } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { useStreamRefresh } from '../provider-credentials/stream-refresh'
import { boardMemorySourceHref } from './memory-graph-model'

const query = graphql`
  query BoardPostMemoriesQuery {
    boardPostMemories {
      unreadableKeepers
      groups {
        postId
        title
        createdAt
        memories {
          keeper
          memoryId
          claim
          firstSeen
        }
      }
    }
  }
`

type BoardPostMemories = BoardPostMemoriesQuery$data['boardPostMemories']
type Group = BoardPostMemories['groups'][number]

const KEY = 'kn:memory:board-posts'

// The answer changes with a Keeper's memory, and with a post: one that is
// deleted or made Direct must leave the screen.
const TOPICS: readonly string[] = ['memory', 'board']
const NOTICES: ReadonlySet<string> = new Set(TOPICS)

function loadBoardPostMemories(reason: 'mount' | 'manual' | 'sse') {
  return resourceCache.fetch<BoardPostMemories>(
    KEY,
    async (signal) => {
      const res = await fetchRelayQuery<BoardPostMemoriesQuery>(query, {}, { signal })
      return res.ok ? ok(res.value.boardPostMemories) : res
    },
    { topics: TOPICS, reason },
  )
}

function keepersOf(group: Group): string[] {
  return [...new Set(group.memories.map((memory) => memory.keeper))]
}

function PostGroup({ group }: { readonly group: Group }) {
  const keepers = keepersOf(group)
  return html`
    <details className="kn-section bpm-post">
      <summary>
        <span className="bpm-title">${group.title}</span>
        <span className="bpm-keepers">
          ${keepers.map((keeper) => html`<${KeeperBadge} key=${keeper} id=${keeper} />`)}
        </span>
        <span className="kn-count">${group.memories.length}건</span>
      </summary>
      <a className="bpm-link" href=${boardMemorySourceHref({ kind: 'observed_board', postId: group.postId, commentId: null })}>
        Board 글 열기 · ${formatDateTimeKo(group.createdAt)}
      </a>
      ${keepers.map((keeper) => html`
        <section key=${keeper} className="bpm-keeper" aria-label=${keeper}>
          <${KeeperBadge} id=${keeper} variant="name" />
          <ul>
            ${group.memories.filter((memory) => memory.keeper === keeper).map((memory) => html`
              <li key=${memory.memoryId}>
                ${memory.claim} <time dateTime=${new Date(memory.firstSeen * 1000).toISOString()}>${formatDateTimeKo(memory.firstSeen)}</time>
              </li>
            `)}
          </ul>
        </section>
      `)}
    </details>
  `
}

/** The Board posts that memories of two or more Keepers were read from, with
 *  what each Keeper remembers of the post. The server joins them by the post
 *  id each memory recorded. */
export function BoardPostMemories() {
  const epoch = sessionEpoch.value
  const read = resourceCache.observe<BoardPostMemories>(KEY).value
  useEffect(() => { void loadBoardPostMemories('mount') }, [epoch])
  useStreamRefresh(NOTICES, () => {
    // After a gap the notice itself may be missing, so nothing marked the entry.
    resourceCache.invalidateKey(KEY)
    void loadBoardPostMemories('sse')
  })

  if (read.kind === 'failed') {
    return html`
      <div className="kn-notice kn-notice--err">
        <span role="alert">같은 글에서 나온 기억을 읽지 못했습니다. ${read.error.message}</span>
        <button type="button" className="btn-ghost btn-sm" onClick=${() => { void loadBoardPostMemories('manual') }}>다시 불러오기</button>
      </div>
    `
  }
  if (read.kind !== 'value') {
    return html`<p role="status"><${InlineSpinner} size="xs" /> 읽는 중입니다.</p>`
  }
  const { groups, unreadableKeepers } = read.data
  return html`
    <section className="kn-stack-2" aria-label="같은 Board 글에서 나온 기억">
      ${unreadableKeepers.length > 0 && html`
        <div className="kn-notice kn-notice--warn" role="status">기억을 읽지 못한 Keeper: ${unreadableKeepers.join(', ')}</div>
      `}
      ${groups.length === 0
        ? html`<p className="dtable-absent">두 Keeper 이상이 함께 기억하는 Board 글이 없습니다.</p>`
        : groups.map((group) => html`<${PostGroup} key=${group.postId} group=${group} />`)}
    </section>
  `
}
