/**
 * The proof of a Goal that waits for the operator's last word, and the button that gives it. The Goals tab and
 * the Inbox both draw this.
 *
 * What is confirmed is what is on the screen: the mutation names the proof this component read, and the server
 * refuses it once the Goal has another. The answer holds the Goal, so every screen that shows it moves with it.
 */

import { useEffect, useRef, useState } from 'react'
import { graphql, useFragment, useMutation } from 'react-relay'
import type { GoalConfirmMutation } from '../../__generated__/GoalConfirmMutation.graphql'
import type {
  GoalConfirmProof_verdict$data,
  GoalConfirmProof_verdict$key,
} from '../../__generated__/GoalConfirmProof_verdict.graphql'
import type { GoalConfirm_goal$key } from '../../__generated__/GoalConfirm_goal.graphql'
import { copyToClipboard } from '../../components/common/copyable-code'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { TimeAgo } from '../../components/common/time-ago'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { pushShellToast, refreshPendingHitl, rereadHitlAfterDecision } from '../../shell/shell-state'
import { goalListKey, refreshGoalList } from './goals-tab-reads'
import { inboxGoalsRead } from './inbox-goals'
import { useSettledDecision } from './settled-decision'

const goalFragment = graphql`
  fragment GoalConfirm_goal on Goal {
    id
    title
    verification {
      __typename
      ... on GoalVerificationLedgerError {
        detail
      }
      ... on GoalVerificationRecord {
        completion {
          __typename
          ... on GoalProofProven {
            verdict {
              ...GoalConfirmProof_verdict
            }
          }
          ... on GoalHumanConfirmed {
            verdict {
              ...GoalConfirmProof_verdict
            }
          }
        }
      }
    }
  }
`

const verdictFragment = graphql`
  fragment GoalConfirmProof_verdict on GoalProofVerdict {
    requestId
    verificationRunId
    criterion {
      revision
    }
    actor
    recordedAt
    evidence {
      __typename
      ... on EvidenceArtifact {
        reference
      }
      ... on EvidenceBoardPost {
        reference
      }
      ... on EvidenceNote {
        reference
      }
      ... on EvidenceTask {
        reference
      }
      ... on EvidenceUnresolvable {
        reference
      }
    }
  }
`

const confirmMutation = graphql`
  mutation GoalConfirmMutation($input: ConfirmGoalInput!) {
    confirmGoal(input: $input) {
      __typename
      ... on GoalConfirmed {
        goal {
          ...GoalsTabCoreGoal_goal
          ...GoalConfirm_goal
          ...GoalVerificationRunsProof_goal
        }
      }
      ... on GoalConfirmationFailed {
        detail
      }
    }
  }
`

function evidenceText(evidence: GoalConfirmProof_verdict$data['evidence']): string {
  switch (evidence.__typename) {
    case 'EvidenceArtifact':
    case 'EvidenceBoardPost':
    case 'EvidenceNote':
    case 'EvidenceTask':
    case 'EvidenceUnresolvable':
      return evidence.reference
    default: {
      const unnamed: '%other' = evidence.__typename
      return `이 화면이 모르는 증거 종류입니다 (${unnamed})`
    }
  }
}

async function copyEvidence(text: string): Promise<void> {
  if (await copyToClipboard(text)) pushShellToast('완료 증거 복사됨', 'success')
  else pushShellToast('완료 증거를 복사하지 못했습니다. 직접 선택해 복사해 주세요.', 'error')
}

/**
 * A list read that is still out may have sampled the Goals before the confirmation, and its answer would put this
 * Goal back among those that wait. It is dropped and the list is read anew. The Shell's list is not in the Relay
 * store, so it is always read again.
 */
function rereadAfterConfirmation(): void {
  if (resourceCache.isFetching(goalListKey)) void refreshGoalList('manual')
  if (resourceCache.isFetching(inboxGoalsRead.key)) void inboxGoalsRead.refresh('manual')
  rereadHitlAfterDecision(['planning'])
  void refreshPendingHitl(undefined, { sources: ['planning'] })
}

function GoalProofToConfirm(props: {
  readonly goalId: string
  readonly title: string
  readonly verdict: GoalConfirmProof_verdict$key
  readonly canConfirm: boolean
  readonly visible: boolean
  readonly onConfirmed?: () => void
}) {
  const verdict = useFragment(verdictFragment, props.verdict)
  const [confirm, confirming] = useMutation<GoalConfirmMutation>(confirmMutation)
  const [failure, setFailure] = useState<string | null>(null)
  const onScreen = useRef(false)
  useEffect(() => {
    onScreen.current = true
    return () => { onScreen.current = false }
  }, [])
  const evidence = evidenceText(verdict.evidence)
  const decide = useSettledDecision(`${props.visible} ${verdict.requestId}`)

  const press = () => {
    const epoch = currentSessionEpoch()
    // The card can be gone before the answer comes: another row was chosen, or the Goal left the list.
    const fail = (why: string) => {
      if (onScreen.current) setFailure(why)
      else if (isEpochCurrent(epoch)) pushShellToast(`목표 "${props.title}" 완료 확정 실패 · ${why}`, 'error')
    }
    setFailure(null)
    confirm({
      variables: {
        input: {
          goalId: props.goalId,
          criterionRevision: verdict.criterion.revision,
          requestId: verdict.requestId,
          verificationRunId: verdict.verificationRunId,
        },
      },
      onError: (error) => fail(error.message),
      onCompleted: ({ confirmGoal }) => {
        switch (confirmGoal.__typename) {
          case 'GoalConfirmed':
            props.onConfirmed?.()
            pushShellToast(`목표 "${props.title}" 완료 확정됨`, 'success')
            rereadAfterConfirmation()
            return
          case 'GoalConfirmationFailed':
            fail(confirmGoal.detail)
            return
          default: {
            const unnamed: '%other' = confirmGoal.__typename
            fail(`이 화면이 모르는 답입니다 (${unnamed})`)
          }
        }
      },
    })
  }

  return html`
    <div className="wk-section-head">
      <div className="wk-muted-sm">
        증명됨 · ${verdict.actor} · <${TimeAgo} timestamp=${verdict.recordedAt} mode="both" />
        · 검증 실행 <span className="mono" data-testid="goal-verification-run-id">${verdict.verificationRunId}</span>
      </div>
      <button type="button" className="btn-ghost" aria-label="완료 증거 복사" title="완료 증거 복사" onClick=${() => void copyEvidence(evidence)}>
        증거 복사
      </button>
    </div>
    <${MarkdownContent} class="wk-prose" text=${evidence} />
    ${failure !== null && html`<div className="wk-notice wk-notice--err" role="alert">완료 확정 실패 · ${failure}</div>`}
    ${props.canConfirm && html`
      <button type="button" className="wk-btn-ok" disabled=${confirming} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(press)}>
        ${confirming ? '확정 중…' : '최종 완료 확정'}
      </button>
    `}
  `
}

/** `goal` waits for its confirmation. */
export function GoalConfirm(props: {
  readonly goal: GoalConfirm_goal$key
  /** Whether this session may confirm it. */
  readonly canConfirm: boolean
  /** Whether the reader sees this. A phone mounts it behind the list. */
  readonly visible: boolean
  /** The server took the confirmation that was given here. */
  readonly onConfirmed?: () => void
}) {
  const { id, title, verification } = useFragment(goalFragment, props.goal)
  switch (verification.__typename) {
    case 'GoalVerificationRecord': {
      const { completion } = verification
      switch (completion.__typename) {
        case 'GoalProofProven':
          return html`
            <${GoalProofToConfirm} goalId=${id} title=${title} verdict=${completion.verdict} canConfirm=${props.canConfirm} visible=${props.visible} onConfirmed=${props.onConfirmed} />
          `
        // The confirmation is recorded and the Goal still waits: the server stopped between the two.
        case 'GoalHumanConfirmed':
          return html`
            <div className="wk-notice wk-notice--warn">
              확정은 기록됐지만 목표가 아직 완료되지 않았습니다. 다시 확정하면 이어서 끝납니다.
            </div>
            <${GoalProofToConfirm} goalId=${id} title=${title} verdict=${completion.verdict} canConfirm=${props.canConfirm} visible=${props.visible} onConfirmed=${props.onConfirmed} />
          `
        // Not asked yet, pending, refuted, or of an older criterion.
        default: {
          const unproven: '%other' = completion.__typename
          void unproven
          return html`<div className="wk-notice wk-notice--warn">지금 기준으로 증명된 기록이 없어 확정할 수 없습니다.</div>`
        }
      }
    }
    case 'GoalVerificationLedgerError':
      return html`<div className="wk-notice wk-notice--err" role="alert">검증 기록을 읽지 못했습니다 · ${verification.detail}</div>`
    default: {
      const unnamed: '%other' = verification.__typename
      return html`<div className="wk-notice wk-notice--warn">이 화면이 모르는 검증 결과입니다 (${unnamed})</div>`
    }
  }
}
