import { batch, signal } from '@preact/signals-react'
import { useState } from 'react'
import { graphql, useMutation } from 'react-relay'
import type { BoardDirectCreateMutation } from '../../../__generated__/BoardDirectCreateMutation.graphql'
import type { BoardDirectRecipientsQuery } from '../../../__generated__/BoardDirectRecipientsQuery.graphql'
import { fetchRelaySnapshot } from '../../../core/relay-environment'
import { holdUnsaved } from '../../../core/unsaved'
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
type Mode = 'PUBLISH' | 'RECOVER'
type Attempt<M extends Mode = Mode> = Draft & {
  readonly confirmedTargets: readonly string[]
  readonly submission: { readonly id: string, readonly mode: M }
}

export function firstSend(draft: Draft, confirmedTargets: readonly string[]): Attempt<'PUBLISH'> {
  return { ...draft, confirmedTargets, submission: { id: uuidV7(), mode: 'PUBLISH' } }
}

export interface Recovery {
  readonly input: Attempt<'RECOVER'>
  readonly refused: boolean
}

// Leaving the Board unmounts the composer while Relay can still be waiting
// for the server. Keep that send and its unresolved replies in this tab only.
const inFlight = signal<Attempt | null>(null)
const unresolved = signal<readonly Recovery[]>([])

export function forgetDirectPosts() {
  batch(() => {
    inFlight.value = null
    unresolved.value = []
  })
}

holdUnsaved({
  isHeld: () => inFlight.peek() !== null || unresolved.peek().length > 0,
  forget: forgetDirectPosts,
})

export function useDirectPost() {
  const [commit] = useMutation<BoardDirectCreateMutation>(publish)
  const sending = inFlight.value !== null
  const recoveries = unresolved.value
  const send = (
    input: Attempt,
    finish: (result: BoardDirectCreateMutation['response']['createDirectBoardPost'], error?: string) => void,
    uncertain: (detail: string) => void,
  ) => {
    inFlight.value = input
    const settle = (answer: () => void) => {
      if (inFlight.peek() !== input) return
      batch(() => {
        inFlight.value = null
        answer()
      })
    }
    try {
      commit({
        variables: { input },
        onCompleted: (data, errors) => settle(() => finish(data.createDirectBoardPost, errors?.[0]?.message)),
        onError: error => settle(() => uncertain(error.message)),
        onUnsubscribe: () => settle(() => uncertain('답을 기다리던 연결이 끊겼습니다.')),
      })
    } catch (error) {
      if (inFlight.peek() !== input) throw error
      settle(() => uncertain(error instanceof Error ? error.message : '전송 결과를 확인하세요.'))
    }
  }
  const recoveryFor = ({ title, body, hearth }: Draft) =>
    recoveries.find(({ input }) => input.title === title && input.body === body && input.hearth === hearth) ?? null
  const remember = (input: Attempt, refused: boolean) => {
    const id = input.submission.id
    const recovery: Recovery = { input: { ...input, submission: { id, mode: 'RECOVER' } }, refused }
    const previous = unresolved.peek()
    const existing = previous.find(entry => entry.input.submission.id === id)
    unresolved.value = existing
      ? previous.map(entry => entry === existing ? recovery : entry)
      : [...previous, recovery]
  }
  const forget = (id: string) => {
    unresolved.value = unresolved.peek().filter(entry => entry.input.submission.id !== id)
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
  return { send, sending, preview, checking, recoveries, recoveryFor, remember, forget }
}

export function PreviousDirectPosts({ entries, current, busy, check }: {
  readonly entries: readonly Recovery[]
  readonly current: Recovery | null
  readonly busy: boolean
  readonly check: (entry: Recovery) => void
}) {
  const others = entries.filter(entry => entry !== current)
  if (!others.length) return null
  return html`
    <section className="kn-notice" aria-label="이전 글 전송 확인">
      <h3 className="kn-section-title">전송 결과를 확인할 글</h3>
      ${others.map(entry => {
        const { title, hearth, body, submission, confirmedTargets } = entry.input
        const description = `board-pending-${submission.id}`
        return html`
          <details className="kn-board-pending-post kn-inset" key=${submission.id}>
            <summary aria-describedby=${description}>${title}</summary>
            <div id=${description}>
              <div>${hearth ?? '게시 위치 미지정'} · ${confirmedTargets.map(name => `@${name}`).join(', ')}</div>
              <p>${body}</p>
            </div>
            <button type="button" className="btn-ghost" disabled=${busy}
              aria-label=${`${title} 전송 결과 확인`} aria-describedby=${description}
              onClick=${() => check(entry)}>전송 결과 확인</button>
          </details>
        `
      })}
    </section>
  `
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
