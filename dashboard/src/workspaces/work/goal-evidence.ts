/**
 * A Goal's latest measurement and the evidence it names.
 *
 * The Goals tab draws this next to the last transition note. The server
 * sorts the evidence text into its kind once (`EvidenceReference`); this
 * module draws each kind and links the two the dashboard has a screen for,
 * a Board post and a Task.
 */

import { useFragment } from 'react-relay'
import { graphql } from 'relay-runtime'
import { html } from '../../lib/html'
import { TimeAgo } from '../../components/common/time-ago'
import { ROUTE, entityPath } from '../../routes/paths'
import type { GoalEvidenceMeasurement_goal$key } from '../../__generated__/GoalEvidenceMeasurement_goal.graphql'
import type { GoalEvidenceReference_evidence$key } from '../../__generated__/GoalEvidenceReference_evidence.graphql'

const goalEvidenceMeasurementFragment = graphql`
  fragment GoalEvidenceMeasurement_goal on Goal {
    measurement {
      __typename
      ... on GoalMeasurementReported {
        criterionRevision
        observedValue
        actor
        recordedAt
        evidence {
          ...GoalEvidenceReference_evidence
        }
      }
      ... on GoalMeasurementNotRecorded {
        criterionRevision
      }
      ... on GoalMeasurementUnavailable {
        reason
      }
    }
  }
`

// A Task is linked by its id and not read here. Reading `EvidenceTask.task`
// fails the whole answer when the Task store cannot be read, and the Goal
// list stays readable then (`GoalTaskLinksUnavailable`).
const goalEvidenceReferenceFragment = graphql`
  fragment GoalEvidenceReference_evidence on EvidenceReference {
    __typename
    ... on EvidenceArtifact {
      reference
      path
    }
    ... on EvidenceNote {
      reference
      text
    }
    ... on EvidenceBoardPost {
      reference
      postId
    }
    ... on EvidenceFusionRun {
      reference
      runId
    }
    ... on EvidenceTask {
      reference
      taskId
    }
    ... on EvidenceUnresolvable {
      reference
    }
  }
`

type Navigate = (path: string) => void

function EvidenceLink(props: { readonly label: string; readonly path: string; readonly onNavigate: Navigate }) {
  return html`
    <button type="button" className="btn-ghost wk-btn-compact" onClick=${() => props.onNavigate(props.path)}>
      ${props.label} →
    </button>
  `
}

function GoalEvidenceReference(props: {
  readonly evidence: GoalEvidenceReference_evidence$key
  readonly onNavigate: Navigate
}) {
  const evidence = useFragment(goalEvidenceReferenceFragment, props.evidence)
  switch (evidence.__typename) {
    case 'EvidenceBoardPost':
      return html`<${EvidenceLink}
        label=${`Board 글 ${evidence.postId}`}
        path=${entityPath(ROUTE.knowledgeBoard, evidence.postId)}
        onNavigate=${props.onNavigate}
      />`
    case 'EvidenceTask':
      return html`<${EvidenceLink}
        label=${`Task ${evidence.taskId}`}
        path=${entityPath(ROUTE.workTasks, evidence.taskId)}
        onNavigate=${props.onNavigate}
      />`
    case 'EvidenceArtifact':
      return html`<span title=${evidence.reference}>산출물 파일 <span className="mono">${evidence.path}</span></span>`
    case 'EvidenceFusionRun':
      return html`<span title=${evidence.reference}>Fusion 실행 <span className="mono">${evidence.runId}</span></span>`
    case 'EvidenceNote':
      return html`<span title=${evidence.reference}>메모 · ${evidence.text}</span>`
    case 'EvidenceUnresolvable':
      return html`<span>종류를 알 수 없는 증거 <span className="mono">${evidence.reference}</span></span>`
    default: {
      // A kind this build does not know arrives under its own name.
      const unnamed: '%other' = evidence.__typename
      return html`<span>이 화면이 모르는 증거 종류입니다 (${unnamed})</span>`
    }
  }
}

function CriterionRevision(props: { readonly revision: string }) {
  return html`기준 버전 <span className="mono wk-sub-id" title=${props.revision}>${props.revision}</span>`
}

/** The Goal's latest measurement under its current criterion. */
export function GoalLatestMeasurement(props: {
  readonly goal: GoalEvidenceMeasurement_goal$key
  readonly onNavigate: Navigate
}) {
  const { measurement } = useFragment(goalEvidenceMeasurementFragment, props.goal)
  switch (measurement.__typename) {
    case 'GoalMeasurementReported':
      return html`
        <div className="wk-notice" data-testid="goal-latest-measurement">
          최근 측정 <strong className="tnum">${measurement.observedValue}</strong>
          <div className="wk-muted-sm">
            ${measurement.actor} · <${TimeAgo} timestamp=${measurement.recordedAt} mode="both" />
            · <${CriterionRevision} revision=${measurement.criterionRevision} />
          </div>
          <div data-testid="goal-measurement-evidence">
            증거 <${GoalEvidenceReference} evidence=${measurement.evidence} onNavigate=${props.onNavigate} />
          </div>
        </div>
      `
    case 'GoalMeasurementNotRecorded':
      return html`
        <div className="wk-notice" data-testid="goal-latest-measurement">
          지금 기준으로 잰 기록이 없습니다.
          <div className="wk-muted-sm"><${CriterionRevision} revision=${measurement.criterionRevision} /></div>
        </div>
      `
    case 'GoalMeasurementUnavailable':
      return html`
        <div className="wk-notice wk-notice--err" role="alert" data-testid="goal-latest-measurement">
          측정 기록을 읽지 못했습니다 · ${measurement.reason}
        </div>
      `
    default: {
      const unnamed: '%other' = measurement.__typename
      return html`
        <div className="wk-notice wk-notice--warn" data-testid="goal-latest-measurement">
          이 화면이 모르는 측정 결과입니다 (${unnamed})
        </div>
      `
    }
  }
}
