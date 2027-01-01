/**
 * The proof of a Goal that waits for the operator's last word, and the button that gives it. The Goals tab and
 * the Inbox both draw this.
 *
 * What is confirmed is what is on the screen: the mutation names the proof this component read, and the server
 * refuses it once the Goal has another. The answer holds the Goal, so every screen that shows it moves with it.
 */

import type { ReactNode } from 'react'
import { graphql, useFragment, useMutation } from 'react-relay'
import { commitMutation } from 'relay-runtime'
import type { GoalConfirmMutation } from '../../__generated__/GoalConfirmMutation.graphql'
import type {
  GoalConfirmProof_verdict$data,
  GoalConfirmProof_verdict$key,
} from '../../__generated__/GoalConfirmProof_verdict.graphql'
import type { GoalConfirm_goal$key } from '../../__generated__/GoalConfirm_goal.graphql'
import { decisionFailureText } from '../../api/keeper-tool-approvals'
import { copyToClipboard } from '../../components/common/copyable-code'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { TimeAgo } from '../../components/common/time-ago'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { apiErrorOf } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { err, ok } from '../../lib/result'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import { confirmationRefusal, proofRevision } from './goal-read-evidence'
import { goalListKey, refreshGoalList } from './goals-tab-reads'
import { inboxGoalsRead, takeOffAwaitingGoals } from './inbox-goals'
import { useSettledDecision } from './settled-decision'

const goalFragment = graphql`
  fragment GoalConfirm_goal on Goal {
    id
    phase {
      kind
    }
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
 * Goal back among those that wait. It is dropped and the list is read anew.
 */
function rereadAfterConfirmation(): void {
  if (resourceCache.isFetching(goalListKey)) void refreshGoalList('manual')
  if (resourceCache.isFetching(inboxGoalsRead.key)) void inboxGoalsRead.refresh('manual')
}

export interface GoalConfirmProps {
  readonly goal: GoalConfirm_goal$key
  /** The domain ID shared with measurements, edits and transitions. */
  readonly goalId: string
  /** Whether it can be confirmed from here. Without, only the proof is shown. */
  readonly canConfirm: boolean
  /** Whether the reader sees this. A phone mounts it behind the list. */
  readonly visible: boolean
  /** Whether the button waits: for a decision on its way, or for a list that is late or could not be read again. */
  readonly disabled: boolean
  /** The Inbox owns this decision even when a different instance sent it. */
  readonly confirming?: boolean
  readonly onSend: () => void
  /** A confirmation, a refusal, or a missing answer. The reader can be elsewhere by then. */
  readonly onAnswer: (refusal: string | null) => void
  /** What stands above the button: why the last press failed. */
  readonly children?: ReactNode
}

function GoalProof(props: Omit<GoalConfirmProps, 'goal'> & {
  readonly nodeId: string
  readonly verdict: GoalConfirmProof_verdict$key
}) {
  const verdict = useFragment(verdictFragment, props.verdict)
  const [confirm, confirmingHere] = useMutation<GoalConfirmMutation>(confirmMutation, (environment, config) =>
    commitMutation<GoalConfirmMutation>(environment, {
      ...config,
      cacheConfig: { metadata: {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        refusal: (answer: unknown) => confirmationRefusal(props.goalId, config.variables.input, answer),
      } },
    }),
  )
  const confirming = props.confirming ?? confirmingHere
  const evidence = evidenceText(verdict.evidence)
  const decide = useSettledDecision(JSON.stringify([
    props.visible, props.goalId, props.nodeId, verdict.criterion.revision, verdict.requestId, verdict.verificationRunId,
  ]))

  const press = () => {
    const epoch = currentSessionEpoch()
    const answered = (refusal: string | null) => {
      if (!isEpochCurrent(epoch)) return
      props.onAnswer(refusal)
      if (refusal === null) rereadAfterConfirmation()
    }
    const input = {
      goalId: props.nodeId,
      criterionRevision: verdict.criterion.revision,
      requestId: verdict.requestId,
      verificationRunId: verdict.verificationRunId,
    }
    const revision = proofRevision(input)
    if (mutationOutbox.isTargetInFlight('goal', props.goalId)) return
    props.onSend()
    void mutationOutbox.submit<GoalConfirmMutation['response']>(
      {
        domain: 'goal',
        actionKind: 'goal_confirm',
        targetId: props.goalId,
        expectedRevision: revision,
        payload: input,
        classifySuccess: (answer) => {
          switch (answer.confirmGoal.__typename) {
            case 'GoalConfirmed':
              return 'confirmed'
            case 'GoalConfirmationFailed':
              return {
                kind: 'rejected',
                error: {
                  kind: 'validation',
                  status: null,
                  code: 'goal_confirmation_failed',
                  message: answer.confirmGoal.detail,
                  retryable: false,
                },
              }
            default:
              return {
                kind: 'reconciling',
                error: {
                  kind: 'decode',
                  status: null,
                  code: 'unknown_goal_confirm_result',
                  message: `이 화면이 모르는 답입니다 (${answer.confirmGoal.__typename})`,
                  retryable: false,
                },
              }
          }
        },
      },
      () =>
        new Promise((resolve) => {
          confirm({
            variables: { input },
            updater: (store, answer) => {
              if (answer?.confirmGoal.__typename === 'GoalConfirmed') takeOffAwaitingGoals(store, props.nodeId)
            },
            onError: (error) => resolve(err(apiErrorOf(error))),
            onCompleted: (response) => resolve(ok(response)),
          })
        }),
    ).then((outcome) => {
      if (outcome.ok) {
        answered(null)
        return
      }
      if (outcome.outcome === 'epoch_stale') return
      if (outcome.outcome === 'rejected' && outcome.error.code === 'goal_confirmation_failed') {
        answered(`완료 확정 실패: ${outcome.error.message}`)
        return
      }
      if (outcome.error.code === 'unknown_goal_confirm_result') {
        answered(outcome.error.message)
        return
      }
      answered(decisionFailureText('완료 확정', outcome.error))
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
    ${props.children}
    ${props.canConfirm && html`
      <button type="button" className="wk-btn-ok" disabled=${props.disabled} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(press)}>
        ${confirming ? '확정 중…' : '최종 완료 확정'}
      </button>
    `}
  `
}

/** A Goal that waits for its confirmation, or that stopped waiting while the reader had it open. */
export function GoalConfirm({ goal: goalKey, ...card }: GoalConfirmProps) {
  const goal = useFragment(goalFragment, goalKey)
  // A deleted Goal leaves the store, and the Inbox can still have it open.
  if (goal == null) return null
  const { id, phase, verification } = goal
  switch (verification.__typename) {
    case 'GoalVerificationRecord': {
      const { completion } = verification
      switch (completion.__typename) {
        case 'GoalProofProven':
        case 'GoalHumanConfirmed':
          return html`
            ${completion.__typename === 'GoalHumanConfirmed' && phase.kind === 'AWAITING_CONFIRMATION' && html`
              <div className="wk-notice wk-notice--warn">
                확정은 기록됐지만 목표가 아직 완료되지 않았습니다. 다시 확정하면 이어서 끝납니다.
              </div>
            `}
            <${GoalProof} nodeId=${id} verdict=${completion.verdict} ...${card} />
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
