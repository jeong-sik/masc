import { graphql } from 'relay-runtime'
import type { WorldConstitutionQuery } from '../../../__generated__/WorldConstitutionQuery.graphql'
import type { WorldConstitution_post$data } from '../../../__generated__/WorldConstitution_post.graphql'
import type { WorldConstitutionDebateQuery } from '../../../__generated__/WorldConstitutionDebateQuery.graphql'
import type { WorldConstitutionSeatQuery } from '../../../__generated__/WorldConstitutionSeatQuery.graphql'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../../core/transport'
import { err, ok, type Result } from '../../../lib/result'
import { entityPath, ROUTE } from '../../../routes/paths'
import { BOARD_COMMENT_PAGE } from '../board/board-filters'

const constitution = graphql`
  query WorldConstitutionQuery {
    worldConstitution {
      current
      restricted
      isolatedLines
      unreadableLines
      records {
        sequence
        kind
        by
        at
        reason
        previous
        article {
          articleId
          text
          author
          writtenAt
          evidence {
            reference
            boardNodeId
          }
        }
      }
    }
  }
`

// The coordinates in the ledger grant no Board access. Resolve only the
// open page's citation through the existing, permission-checked Board nodes.
const debate = graphql`
  query WorldConstitutionDebateQuery($id: ID!, $count: Int!) {
    node(id: $id) {
      ... on BoardPost @alias(as: "sourcePost") {
        ...WorldConstitution_post @relay(mask: false)
      }
      ... on BoardComment @alias(as: "sourceComment") {
        commentId
        author
        content
        createdAt
        audience {
          __typename
          ... on BoardAudienceTargets { targets }
        }
        post {
          ...WorldConstitution_post @relay(mask: false)
        }
      }
    }
  }
`

void graphql`
  fragment WorldConstitution_post on BoardPost {
    postId
    title
    author
    createdAt
    body
    audience {
      __typename
      ... on BoardAudienceTargets { targets }
    }
    closed {
      closedBy
      summary
    }
    comments(last: $count) {
      pageInfo { hasPreviousPage }
      edges {
        node {
          commentId
          author
          content
          createdAt
        }
      }
    }
  }
`

const seat = graphql`
  query WorldConstitutionSeatQuery($name: String!) {
    keepers(name: $name) {
      members {
        name
        observation {
          __typename
          ... on KeeperRosterReady { group candleBalanceMilli }
          ... on KeeperRosterDeclared { group candleBalanceMilli }
          ... on KeeperRosterUnreadable { group candleBalanceMilli }
        }
      }
    }
  }
`

type Ledger = WorldConstitutionQuery['response']['worldConstitution']
export type Change = Ledger['records'][number]
export type Edition = Change & { readonly article: NonNullable<Change['article']> }

function hasText(row: Change): row is Edition {
  return row.article != null
}

// The roster-aware server fold owns membership and ordering. A past text
// with no visible successor was not necessarily repealed.
function indexBook(ledger: Ledger, readAt: number) {
  const invalid = () => err(decodeFailed('헌법 원장의 조항과 변경 이력이 맞지 않습니다.'))
  const byRecord = new Map<number, Edition>()
  const endedBy = new Map<number, Change>()
  for (const change of ledger.records) {
    switch (change.kind) {
      case 'REMOVED':
        if (hasText(change)) return invalid()
        break
      case 'ADDED':
      case 'REPLACED':
        if (!hasText(change) || byRecord.has(change.sequence)) return invalid()
        byRecord.set(change.sequence, change)
        break
      default: return invalid()
    }
    for (const record of change.previous) {
      if (record >= change.sequence || !byRecord.has(record) || endedBy.has(record)) return invalid()
      endedBy.set(record, change)
    }
  }
  const held = new Set(ledger.current)
  const current: Edition[] = []
  for (const sequence of ledger.current) {
    const row = byRecord.get(sequence)
    if (!row || endedBy.has(sequence)) return invalid()
    current.push(row)
  }
  const archive = Array.from(byRecord.values()).filter(row => !held.has(row.sequence)).reverse()
  return ok({ ledger, current, archive, byRecord, endedBy, readAt })
}

export type Book = Extract<ReturnType<typeof indexBook>, { ok: true }>['value']

export function pagePath(row: Edition): string {
  return `${entityPath(ROUTE.knowledgeConstitution, row.article.articleId)}?record=${row.sequence}`
}

export async function readBook(signal: AbortSignal) {
  const result = await fetchRelaySnapshot<WorldConstitutionQuery>(constitution, {}, { signal, noStore: true })
  return result.ok ? indexBook(result.value.worldConstitution, Date.now() / 1000) : result
}

type Post = Omit<WorldConstitution_post$data, ' $fragmentType'>
type Source = NonNullable<WorldConstitutionDebateQuery['response']['node']>

export interface Discussion {
  readonly post: Post
  readonly cited: NonNullable<Source['sourceComment']> | null
  readonly comments: ReadonlyArray<Post['comments']['edges'][number]['node']>
}

export async function readDebate(id: string, signal: AbortSignal): Promise<Result<Discussion | null, ApiError>> {
  const result = await fetchRelaySnapshot<WorldConstitutionDebateQuery>(
    debate, { id, count: BOARD_COMMENT_PAGE }, { signal, noStore: true })
  if (!result.ok) return result
  const node = result.value.node
  const cited = node?.sourceComment ?? null
  const post = node?.sourcePost ?? cited?.post
  if (!post) return ok(null)
  const comments = post.comments.edges.map(edge => edge.node).reverse()
    .filter(comment => comment.commentId !== cited?.commentId)
  return ok({ post, cited, comments })
}

export async function readSeat(name: string, signal: AbortSignal) {
  const result = await fetchRelaySnapshot<WorldConstitutionSeatQuery>(seat, { name }, { signal, noStore: true })
  if (!result.ok) return result
  const member = result.value.keepers.members.find(row => row.name === name)
  return ok(member?.observation.__typename === '%other' ? null : member?.observation ?? null)
}
