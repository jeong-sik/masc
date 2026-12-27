import { useState } from 'react'
import { graphql, useMutation, useRelayEnvironment } from 'react-relay'
import { fetchQuery } from 'relay-runtime'
import type { BoardDirectCreateMutation } from '../../../__generated__/BoardDirectCreateMutation.graphql'
import type { BoardDirectRecipientsQuery } from '../../../__generated__/BoardDirectRecipientsQuery.graphql'

const recipients = graphql`
  query BoardDirectRecipientsQuery($body: String!, $title: String!) {
    boardDirectRecipients(body: $body, title: $title) {
      __typename
      ... on BoardAudienceTargets {
        targets
      }
      ... on BoardDirectRecipientsUnavailable {
        detail
      }
    }
  }
`

const publish = graphql`
  mutation BoardDirectCreateMutation($input: CreateDirectBoardPostInput!) {
    createDirectBoardPost(input: $input) {
      __typename
      ... on BoardPostCreated {
        post {
          id
        }
      }
      ... on BoardPostCreationUnconfirmed {
        detail
      }
      ... on BoardWriteFailed {
        detail
      }
    }
  }
`

export function useDirectPost() {
  const environment = useRelayEnvironment()
  const [commit, sending] = useMutation<BoardDirectCreateMutation>(publish)
  const [checking, setChecking] = useState(false)
  // A spelling can now belong to a different Keeper. Always ask the server.
  const preview = async (text: BoardDirectRecipientsQuery['variables']) => {
    setChecking(true)
    try {
      const answer = await fetchQuery<BoardDirectRecipientsQuery>(
        environment, recipients, text, { fetchPolicy: 'network-only' },
      ).toPromise()
      return answer?.boardDirectRecipients
    } finally {
      setChecking(false)
    }
  }
  return { commit, sending, preview, checking }
}
