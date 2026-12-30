/** Adds a comment to a post, and to the end of its comments on the screen. */

import { useCallback } from 'react'
import { graphql, useMutation } from 'react-relay'
import { ConnectionHandler } from 'relay-runtime'
import type { BoardCommentWriteMutation } from '../../../__generated__/BoardCommentWriteMutation.graphql'

const writeMutation = graphql`
  mutation BoardCommentWriteMutation($input: AddBoardCommentInput!, $connections: [ID!]!) {
    addBoardComment(input: $input) {
      __typename
      ... on BoardCommentAdded {
        comment @appendNode(connections: $connections, edgeTypeName: "BoardCommentEdge") {
          id
          commentId
          content
          parent { id }
          createdAt
          post {
            id
            replyCount
          }
          ...BoardAuthorKarma_entry
          ...BoardComment_comment
        }
      }
      ... on BoardWriteFailed {
        detail
      }
    }
  }
`

export interface NewComment {
  readonly content: string
  /** The comment it answers, by its Node id. */
  readonly parentId: string | null
  readonly attachmentIds: readonly string[]
}

/** Gives the id of the comment. Rejects with why it was not added. */
export type WriteComment = (comment: NewComment) => Promise<string>

/** `postId` is the post's Node id. */
export function useWriteComment(postId: string): WriteComment {
  const [commit] = useMutation<BoardCommentWriteMutation>(writeMutation)
  return useCallback(({ content, parentId, attachmentIds }) => new Promise<string>((resolve, reject) => {
    commit({
      variables: {
        input: { postId, parentId, content, attachmentIds: [...attachmentIds] },
        connections: [ConnectionHandler.getConnectionID(postId, 'BoardComments_comments')],
      },
      onError: reject,
      onCompleted: ({ addBoardComment: answer }) => {
        switch (answer.__typename) {
          case 'BoardCommentAdded':
            resolve(answer.comment.commentId)
            return
          case 'BoardWriteFailed':
            reject(new Error(answer.detail))
            return
          default: {
            const unnamed: '%other' = answer.__typename
            void unnamed
            reject(new Error('댓글이 올라갔는지 이 화면이 알 수 없습니다. 화면을 새로고침하세요.'))
          }
        }
      },
    })
  }), [commit, postId])
}
