import { useState } from 'react'
import { graphql, useMutation } from 'react-relay'
import type { BoardDirectCreateMutation } from '../../../__generated__/BoardDirectCreateMutation.graphql'
import type { BoardDirectRecipientsQuery } from '../../../__generated__/BoardDirectRecipientsQuery.graphql'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import { html } from '../../../lib/html'
import { uuidV7 } from '../../../lib/uuid'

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

type Draft = BoardDirectRecipientsQuery['variables'] & { readonly hearth: string | null }
type Attempt = Draft & {
  readonly confirmedTargets: readonly string[]
  readonly submission: { readonly id: string, readonly mode: 'PUBLISH' | 'RECOVER' }
}

export function firstSend(draft: Draft, confirmedTargets: readonly string[]): Attempt {
  return { ...draft, confirmedTargets, submission: { id: uuidV7(), mode: 'PUBLISH' } }
}

// The Board is remounted when the account changes. Closing the form, losing
// another reply or retyping the same draft must not authorize another write.
interface Recovery {
  readonly input: Attempt
  readonly refused: boolean
}

export function useDirectPost() {
  const [commit, sending] = useMutation<BoardDirectCreateMutation>(publish)
  const [recoveries, setRecoveries] = useState<readonly Recovery[]>([])
  const recoveryFor = ({ title, body, hearth }: Draft) =>
    recoveries.find(({ input }) => input.title === title && input.body === body && input.hearth === hearth) ?? null
  const remember = (input: Attempt, refused: boolean) => {
    const id = input.submission.id
    const recovery: Recovery = { input: { ...input, submission: { id, mode: 'RECOVER' } }, refused }
    setRecoveries(previous => [...previous.filter(entry => entry.input.submission.id !== id), recovery])
  }
  const forget = (id: string) => {
    setRecoveries(previous => previous.filter(entry => entry.input.submission.id !== id))
  }
  const [checking, setChecking] = useState(false)
  // A spelling can now belong to a different Keeper. Always ask the server.
  const preview = async (text: BoardDirectRecipientsQuery['variables']) => {
    setChecking(true)
    try {
      const answer = await fetchRelaySnapshot<BoardDirectRecipientsQuery>(
        recipients, text, { privateVariables: true },
      )
      return answer.ok ? answer.value.boardDirectRecipients : null
    } finally {
      setChecking(false)
    }
  }
  return { commit, sending, preview, checking, recoveryFor, remember, forget: () => setLast(null) }
}

export function DirectRecovery({ recovery, busy, check, startOver }: {
  readonly recovery: Recovery
  readonly busy: boolean
  readonly check: () => void
  readonly startOver: () => void
}) {
  return html`
    <div className="kn-notice kn-inset kn-board-confirm-readers" role="status">
      <span>이미 보낸 글을 찾습니다. 확인해도 새 글이 올라가지 않습니다.</span>
      <button type="button" className="btn-primary" disabled=${busy} onClick=${check}>전송 결과 확인</button>
      ${recovery.refused && html`
        <span>새 글로 보내면 같은 글이 두 번 올라갈 수 있습니다.</span>
        <button type="button" className="btn-ghost" disabled=${busy} onClick=${startOver}>새 글로 작성</button>
      `}
    </div>
  `
}
