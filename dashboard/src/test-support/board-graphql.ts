import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { buildSchema, graphqlSync } from 'graphql'
import type { PersonalKeepersWireListQuery$data } from '../__generated__/PersonalKeepersWireListQuery.graphql'
import { isRecord } from '../lib/type-guards'
import { graphqlText, parseGraphqlRequest } from './graphql-request'

const schema = buildSchema(readFileSync(resolve(import.meta.dirname, '../../../schema.graphql'), 'utf8'))

type Fields = Record<string, unknown>

interface Entry {
  readonly author: string
  readonly createdAtIso: string
  readonly audience: Fields | null
  /** Members of `AttachmentResult`, with their `__typename`. */
  readonly attachments: readonly Fields[]
  votes: number
  /** `null` when the votes cannot be read. */
  currentVote: 'UP' | 'DOWN' | 'NONE' | null
  /** `null` when the ledger cannot be read. */
  reactions: { readonly emoji: string; count: number; reacted: boolean }[] | null
}

export interface FakeComment extends Entry {
  readonly commentId: string
  readonly parentId: string | null
  readonly content: string
}

export interface FakePost extends Entry {
  readonly postId: string
  readonly visibility: 'INTERNAL' | 'DIRECT' | 'PUBLIC' | 'UNLISTED'
  readonly title: string
  readonly body: string
  readonly hearth: string | null
  readonly postKind: 'HUMAN' | 'AUTOMATION' | 'SYSTEM'
  readonly turnRef: string | null
  readonly media: readonly Fields[]
  authorChanges: number
  closed: {
    readonly closedBy: string
    readonly summary: string | null
    readonly successorId: string | null
  } | null
  readonly comments: FakeComment[]
  pinned: boolean
}

const entry = (): Entry => ({
  author: 'sangsu',
  createdAtIso: '2026-12-24T05:00:00Z',
  audience: null,
  attachments: [],
  votes: 0,
  currentVote: 'NONE',
  reactions: [],
})

export const fakeComment = (commentId: string, over: Partial<FakeComment> = {}): FakeComment =>
  ({ ...entry(), commentId, parentId: null, content: `Says ${commentId}`, ...over })

export const fakePost = (postId: string, over: Partial<FakePost> = {}): FakePost => ({
  ...entry(),
  postId,
  visibility: 'INTERNAL',
  title: `Title of ${postId}`,
  body: `Body of ${postId}`,
  hearth: null,
  postKind: 'HUMAN',
  turnRef: null,
  media: [],
  authorChanges: 0,
  closed: null,
  comments: [],
  pinned: false,
  ...over,
})

const nodeId = (type: string, id: string) => btoa(`${type}:${id}`)
const seconds = (iso: string) => Date.parse(iso) / 1000

/** The rows after `after`, which is the key of a row. */
function connection<T>(rows: readonly T[], key: (row: T) => string, node: (row: T) => Fields, asked: Fields): Fields {
  const after = typeof asked.after === 'string' ? rows.findIndex((row) => key(row) === asked.after) + 1 : 0
  const end = typeof asked.first === 'number' ? Math.min(after + asked.first, rows.length) : rows.length
  const start = typeof asked.last === 'number' ? Math.max(after, end - asked.last) : after
  const shown = rows.slice(start, end)
  const keys = shown.map(key)
  return {
    edges: shown.map((row) => ({ cursor: key(row), node: node(row) })),
    pageInfo: {
      hasNextPage: start + shown.length < rows.length,
      hasPreviousPage: start > 0,
      startCursor: keys[0] ?? null,
      endCursor: keys.at(-1) ?? null,
    },
  }
}

/**
 * A Board in memory, newest post first. It answers a request by executing it against `schema.graphql`, so a request
 * or an answer that the schema does not allow shows up in `faults`.
 */
export function fakeBoard(posts: readonly FakePost[]) {
  const subBoards = new Map<string, Fields>()
  const directSends = new Map<string, { readonly post: FakePost, readonly input: Fields }>()
  const board = {
    posts: [...posts],
    uploaded: new Map<string, Fields>(),
    /** The total the server gives this reader, including posts off this page. */
    credits: new Map<string, number>(),
    /** The Board's files that the server could not read whole. */
    unreadableSources: [] as readonly ('POSTS' | 'COMMENTS' | 'VOTES' | 'REACTIONS')[],
    subBoards: (): Fields => ({ __typename: 'BoardSubBoardsReady', subBoards: [...subBoards.values()] }),
    /** Every write is refused with this. */
    refusal: null as string | null,
    unresolvedRecipients: [] as readonly string[],
    directRecipients: [] as readonly string[],
    personalKeepers: [] as PersonalKeepersWireListQuery$data['personalKeepers'],
    asked: [] as { readonly operation: string; readonly variables: Fields }[],
    faults: [] as string[],
    /** Answers one operation in the Board's place. `answer` gives what the Board would have said. */
    instead: new Map<string, (answer: () => Response) => Response | Promise<Response>>(),
    /** The variables of every request for one operation, oldest first. */
    variablesOf: (operation: string) => board.asked.filter((one) => one.operation === operation).map((one) => one.variables),
    fetch: async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
      const request = parseGraphqlRequest(input, init)
      const text = graphqlText(input, init)
      if (request === null || text === null) {
        board.faults.push(`not a Board request: ${input instanceof Request ? input.url : String(input)}`)
        return new Response(null, { status: 404 })
      }
      board.asked.push({ operation: request.op, variables: request.vars })
      const answer = () => {
        const said = graphqlSync({ schema, source: text, rootValue: root, variableValues: request.vars, operationName: request.op })
        for (const error of said.errors ?? []) board.faults.push(`${request.op}: ${error.message}`)
        return Response.json(said)
      }
      const instead = board.instead.get(request.op)
      return instead ? instead(answer) : answer()
    },
  }

  const attachmentsFor = (ids: unknown): Fields[] => {
    if (!Array.isArray(ids)) return []
    const unique = new Set(ids.map(String))
    return Array.from(unique, attachmentId => board.uploaded.get(attachmentId)
      ?? { __typename: 'AttachmentUnavailable', attachmentId, detail: 'file unavailable' })
  }
  const common = (row: Entry): Fields => ({
    ...row,
    authorKarma: board.credits.get(row.author) ?? 0,
    unreadableKarmaSources: board.unreadableSources.filter((source) => source !== 'REACTIONS'),
    createdAt: seconds(row.createdAtIso),
    supportedReactionEmojis: ['👍', '🔥'],
  })
  const ancestorsOf = (post: FakePost, { parentId }: FakeComment): readonly FakeComment[] =>
    post.comments.filter((one) => one.commentId === parentId).flatMap((one) => [...ancestorsOf(post, one), one])
  const commentNode = (post: FakePost, comment: FakeComment): Fields => {
    const above = ancestorsOf(post, comment)
    const parent = above.at(-1)
    return {
      ...common(comment),
      __typename: 'BoardComment',
      id: nodeId('BoardComment', comment.commentId),
      post: () => postNode(post),
      parent: parent === undefined ? null : () => commentNode(post, parent),
      ancestors: () => above.map((one) => commentNode(post, one)),
    }
  }
  const predecessorsOf = (post: FakePost): readonly FakePost[] =>
    board.posts.filter((one) => one.closed?.successorId === post.postId).flatMap((one) => [one, ...predecessorsOf(one)])
  const revision = (post: FakePost) => JSON.stringify([post.author, post.title, post.body, post.closed, post.authorChanges])
  const postNode = (post: FakePost): Fields => ({
    ...common(post),
    __typename: 'BoardPost',
    id: nodeId('BoardPost', post.postId),
    authorRevision: revision(post),
    visibility: post.visibility,
    origin: post.turnRef === null ? null : { turnRef: post.turnRef },
    updatedAt: seconds(post.createdAtIso),
    updatedAtIso: post.createdAtIso,
    predecessors: () => predecessorsOf(post).map(postNode),
    predecessorCount: () => predecessorsOf(post).length,
    attachmentCount: post.attachments.length,
    successor: () => board.posts.filter((one) => one.postId === post.closed?.successorId).map(postNode)[0] ?? null,
    replyCount: post.comments.length,
    comments: (asked: Fields) =>
      connection(post.comments, (one) => one.commentId, (one) => commentNode(post, one), asked),
    comment: ({ id }: { id: string }) => {
      const comment = post.comments.find((one) => one.commentId === id)
      return comment === undefined ? null : commentNode(post, comment)
    },
  })
  const postById = (id: unknown) => board.posts.find((post) => nodeId('BoardPost', post.postId) === id)
  const entryById = (id: unknown): { readonly row: Entry; readonly node: () => Fields } | undefined => {
    for (const post of board.posts) {
      if (nodeId('BoardPost', post.postId) === id) return { row: post, node: () => postNode(post) }
      const comment = post.comments.find((one) => nodeId('BoardComment', one.commentId) === id)
      if (comment !== undefined) return { row: comment, node: () => commentNode(post, comment) }
    }
    return undefined
  }

  /** A write to something the Board has. */
  const write = <T>(found: T | undefined, change: (found: T) => Fields): Fields =>
    board.refusal !== null ? { __typename: 'BoardWriteFailed', detail: board.refusal }
      : found === undefined ? { __typename: 'BoardWriteFailed', detail: 'no such entry' }
        : change(found)
  type Input = { readonly input: Fields }
  const changeClosure = (input: Fields, closed: FakePost['closed']) => write(postById(input.postId), (post) => {
    if (input.expectedAuthorRevision !== revision(post)) return { __typename: 'BoardWriteFailed', detail: 'post changed' }
    post.closed = closed
    post.authorChanges++
    return { __typename: 'BoardEntryWritten', entry: postNode(post) }
  })
  const createPost = (input: Fields, visibility: 'DIRECT' | 'INTERNAL') => write(input, () => {
    const confirmed = input.confirmedTargets
    const sameTargets = (expected: unknown) => Array.isArray(expected) && Array.isArray(confirmed)
      && expected.length === confirmed.length && expected.every((name, index) => name === confirmed[index])
    // The server checks the current audience before looking up a saved send.
    const targets = board.directRecipients
    if (visibility === 'DIRECT' && (targets.length === 0 || !sameTargets(targets))) {
      return { __typename: 'BoardWriteFailed', detail: 'recipient list changed' }
    }
    const submission = visibility === 'DIRECT' && isRecord(input.submission) ? input.submission : null
    if (submission && typeof submission.id === 'string' && submission.mode === 'RECOVER') {
      const previous = directSends.get(submission.id)
      if (!previous || !board.posts.includes(previous.post)) {
        return { __typename: 'BoardWriteFailed', detail: 'no retained post' }
      }
      const original = previous.input
      if (input.title !== original.title || input.body !== original.body || input.hearth !== original.hearth
        || !sameTargets(original.confirmedTargets)) {
        return { __typename: 'BoardWriteFailed', detail: 'submission input changed' }
      }
      return { __typename: 'BoardPostCreated', post: postNode(previous.post) }
    }
    const post = fakePost(`p-new-${board.posts.length}`, {
      author: 'operator', title: String(input.title), body: String(input.body), visibility,
      audience: visibility === 'DIRECT' ? { __typename: 'BoardAudienceTargets', targets } : null,
      hearth: typeof input.hearth === 'string' ? input.hearth : null,
      attachments: attachmentsFor(input.attachmentIds),
    })
    board.posts.unshift(post)
    if (submission && typeof submission.id === 'string') directSends.set(submission.id, { post, input })
    return { __typename: 'BoardPostCreated', post: postNode(post) }
  })
  const root = {
    personalKeepers: () => board.personalKeepers,
    boardPosts: (asked: Fields) => ({
      ...connection(
        board.posts.filter((post) =>
          (asked.hearth == null || post.hearth === asked.hearth)
          && (asked.listedOnly !== true || post.visibility === 'PUBLIC' || post.visibility === 'INTERNAL')
          && (asked.query == null || `${post.title} ${post.body}`.includes(String(asked.query)))
          && (asked.excludeSystem !== true || post.postKind !== 'SYSTEM')
          && (asked.excludeSuperseded !== true || post.closed?.successorId == null)),
        (post) => post.postId, postNode, asked,
      ),
      unreadableSources: board.unreadableSources,
    }),
    boardPost: ({ id }: { id: string }) => {
      const post = board.posts.find((one) => one.postId === id)
      return post === undefined ? { __typename: 'BoardPostNotFound', postId: id } : postNode(post)
    },
    boardHearths: () => {
      const counts = new Map<string, number>()
      for (const { hearth } of board.posts) if (hearth !== null) counts.set(hearth, (counts.get(hearth) ?? 0) + 1)
      return [...counts].map(([name, count]) => ({ name, count }))
    },
    boardSubBoards: () => board.subBoards(),
    createBoardSubBoard: ({ input }: Input) => write(input, () => {
      const slug = String(input.slug).trim().toLowerCase()
      if (subBoards.has(slug)) return { __typename: 'BoardWriteFailed', detail: 'address in use' }
      const row = {
        __typename: 'BoardSubBoard', id: nodeId('BoardSubBoard', slug), slug,
        name: input.name, description: input.description, postCount: board.posts.filter(post => post.hearth === slug).length,
      }
      subBoards.set(slug, row)
      return row
    }),
    node: ({ id }: { id: string }) => entryById(id)?.node() ?? null,
    boardDirectRecipients: () => board.directRecipients.length === 0
      ? { __typename: 'BoardDirectRecipientsUnavailable', detail: 'no registered recipients' }
      : { __typename: 'BoardAudienceTargets', targets: board.directRecipients },
    createDirectBoardPost: ({ input }: Input) => createPost(input, 'DIRECT'),
    createBoardPost: ({ input }: Input) => createPost(input, 'INTERNAL'),
    editBoardPost: ({ input }: Input) => write(postById(input.postId), (post) => {
      if (input.expectedAuthorRevision !== revision(post)) return { __typename: 'BoardWriteFailed', detail: 'post changed' }
      const edited = {
        ...post, title: String(input.title).trim(), body: String(input.body).trim(), authorChanges: post.authorChanges + 1,
      }
      board.posts[board.posts.indexOf(post)] = edited
      return { __typename: 'BoardPostEdited', post: postNode(edited), unresolvedRecipients: board.unresolvedRecipients }
    }),
    addBoardComment: ({ input }: Input) => write(postById(input.postId), (post) => {
      if (post.closed) return { __typename: 'BoardWriteFailed', detail: 'the post is closed' }
      const parent = post.comments.find((one) => nodeId('BoardComment', one.commentId) === input.parentId)
      const comment = fakeComment(`c-new-${post.comments.length}`, {
        author: 'operator', content: String(input.content), parentId: parent?.commentId ?? null,
        attachments: attachmentsFor(input.attachmentIds),
        createdAtIso: '2026-12-25T05:00:00Z',
      })
      post.comments.push(comment)
      return { __typename: 'BoardCommentAdded', comment: commentNode(post, comment) }
    }),
    castBoardVote: ({ input }: Input) => write(entryById(input.targetId), ({ row, node }) => {
      const direction = input.direction === 'UP' ? 'UP' : 'DOWN'
      const worth = { UP: 1, DOWN: -1, NONE: 0 }
      row.votes += worth[direction] - worth[row.currentVote ?? 'NONE']
      row.currentVote = direction
      return { __typename: 'BoardEntryWritten', entry: node() }
    }),
    toggleBoardReaction: ({ input }: Input) => write(entryById(input.targetId), ({ row, node }) => {
      const emoji = String(input.emoji)
      const reactions = row.reactions ?? []
      const used = reactions.find((one) => one.emoji === emoji)
      if (used === undefined) reactions.push({ emoji, count: 1, reacted: true })
      else {
        used.count += used.reacted ? -1 : 1
        used.reacted = !used.reacted
      }
      row.reactions = reactions.filter((one) => one.count > 0)
      return { __typename: 'BoardEntryWritten', entry: node() }
    }),
    setBoardReaction: ({ input }: Input) => write(entryById(input.targetId), ({ row, node }) => {
      const emoji = String(input.emoji)
      const active = input.active === true
      const reactions = row.reactions ?? []
      const used = reactions.find((one) => one.emoji === emoji)
      if (active) {
        if (used === undefined) reactions.push({ emoji, count: 1, reacted: true })
        else if (!used.reacted) {
          used.count += 1
          used.reacted = true
        }
      } else if (used !== undefined && used.reacted) {
        used.count -= 1
        used.reacted = false
      }
      row.reactions = reactions.filter((one) => one.count > 0)
      return { __typename: 'BoardEntryWritten', entry: node() }
    }),
    closeBoardPost: ({ input }: Input) => changeClosure(input, {
      closedBy: 'acct-admin-1',
      summary: String(input.summary),
      successorId: typeof input.successorPostId === 'string' ? input.successorPostId : null,
    }),
    reopenBoardPost: ({ input }: Input) => changeClosure(input, null),
    setBoardPostPinned: ({ input }: Input) => write(postById(input.postId), (post) => {
      post.pinned = input.pinned === true
      return { __typename: 'BoardEntryWritten', entry: postNode(post) }
    }),
    deleteBoardPost: ({ input }: Input) => write(postById(input.postId), (post) => {
      board.posts.splice(board.posts.indexOf(post), 1)
      return { __typename: 'BoardPostDeleted', deletedId: input.postId }
    }),
  }
  return board
}
