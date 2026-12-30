import { graphql } from 'relay-runtime'
import type { WorldBoardQuery } from '../../../__generated__/WorldBoardQuery.graphql'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import { ok } from '../../../lib/result'

// A bounded public square. Do not use the operator's right to see a directed
// message as permission to send it to the narrator.
const board = graphql`
  query WorldBoardQuery {
    boardPosts(first: 8, sortBy: UPDATED, listedOnly: true, excludeSystem: true, excludeSuperseded: true) {
      unreadableSources
      pageInfo { hasNextPage }
      edges {
        node {
          postId
          author
          title
          updatedAt
          visibility
          replyCount
          comments(last: 1) {
            edges {
              node {
                author
                content
                createdAt
              }
            }
          }
        }
      }
    }
  }
`

type Posts = WorldBoardQuery['response']['boardPosts']

export function square(posts: Posts) {
  const visible = posts.edges.flatMap(({ node }) => {
    if (node.visibility !== 'PUBLIC' && node.visibility !== 'INTERNAL') return []
    const reply = node.comments.edges.at(-1)?.node
    return [{
      id: node.postId, title: node.title, author: node.author, visibility: node.visibility, replies: node.replyCount,
      updated: Math.max(node.updatedAt, reply?.createdAt ?? node.updatedAt),
      reply: reply ? { author: reply.author, text: reply.content } : null,
    }]
  })
  return { posts: visible, unreadableSources: posts.unreadableSources, hasNextPage: posts.pageInfo.hasNextPage }
}

export type Square = ReturnType<typeof square>

export async function readSquare(signal: AbortSignal) {
  const result = await fetchRelaySnapshot<WorldBoardQuery>(board, {}, { signal, noStore: true })
  return result.ok ? ok(square(result.value.boardPosts)) : result
}
