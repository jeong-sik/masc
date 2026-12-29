/** The walkthrough's coach: the steps, what to do now, and the ways to run a step, keep the patch or leave. */

import { html } from '../../lib/html'
import type { PatchbayPractice } from '../../routes/paths'
import {
  walkthroughKeepBlockedCopy,
  type WalkthroughProgress,
  type WalkthroughTrack,
} from './patchbay-walkthrough'

export interface WalkthroughCoachProps {
  readonly track: WalkthroughTrack
  readonly progress: WalkthroughProgress
  readonly practice: PatchbayPractice | null
  readonly isAdmin: boolean
  readonly canWrite: boolean
  /** Groups of the lesson the workspace does not have. The patch cannot be kept without them. */
  readonly missingGroupIds: readonly string[]
  /** Shows the lesson's signal once more. */
  readonly onReplay: () => void
  readonly onRunStep: () => void
  readonly onKeep: () => void
  readonly onExit: () => void
}

function doneCopy({ practice, isAdmin, canWrite, missingGroupIds }: WalkthroughCoachProps): string {
  if (practice === 'course-2') {
    return '「신호 다시 보기」로 실패를 따라가세요. 성공 선은 다음 턴에 동봉되는지 확인하세요.'
  }
  if (practice === 'course-1') {
    return '「신호 다시 보기」로 경로를 확인하거나 「서버 템플릿」에서 더 많은 그룹을 잇는 방법을 살펴보세요.'
  }
  if (!canWrite) return '「연습 종료」를 누르면 이전 작업 상태로 돌아갑니다. 읽기 전용 세션에서는 저장 없이 실습만 진행됩니다.'
  return missingGroupIds.length > 0
    ? walkthroughKeepBlockedCopy(missingGroupIds, isAdmin)
    : '「연습 패치 남기기」를 누르면 꺼진 채로 저장 전 초안에 남고, 「연습 종료」를 누르면 이전 작업 상태로 돌아갑니다.'
}

export function WalkthroughCoach(props: WalkthroughCoachProps) {
  const { track, progress, practice, canWrite, missingGroupIds } = props
  const { activeStepIndex, allDone } = progress
  const activeStep = activeStepIndex !== null ? track.steps[activeStepIndex] ?? null : null
  const doneCount = progress.completedSteps.filter(Boolean).length
  const replay = practice === 'example' || (practice !== null && allDone)
  return html`
    <section
      className="pb-walkthrough-coach"
      data-testid="pb-walkthrough-coach"
      data-track-id=${track.id}
      data-done=${allDone ? 'true' : 'false'}
      aria-label="Patchbay 따라해보기 안내"
    >
      <div className="pb-wt-top">
        <div className="pb-wt-head">
          ${practice === null && html`<span className="pb-wt-tag">연습 · 미저장</span>`}
          <strong className="pb-wt-title">${track.title}</strong>
          <span className="pb-wt-count mono tnum">${doneCount}/${track.steps.length}</span>
        </div>
        <ol className="pb-wt-pills" aria-label="실습 단계">
          ${track.steps.map((step, idx) => {
            const isDone = progress.completedSteps[idx] === true
            const isCurrent = activeStepIndex === idx
            const state = isDone ? 'done' : isCurrent ? 'active' : 'todo'
            return html`
              <li
                key=${step.id}
                className="pb-wt-pill"
                data-testid=${`pb-wt-step-${idx + 1}`}
                data-state=${state}
                aria-current=${isCurrent ? 'step' : undefined}
              >
                <span className="pb-wt-pill-num" aria-hidden="true">${isDone ? '✓' : idx + 1}</span>
                <span>${step.title}</span>
              </li>
            `
          })}
        </ol>
        <div className="pb-wt-actions">
          ${(replay || !allDone) && html`
            <button
              type="button"
              className=${`pb-btn pb-btn--sm ${replay ? 'pb-btn--pulse' : 'pb-btn--primary'}`}
              data-testid=${replay ? 'pb-practice-pulse' : 'pb-walkthrough-autofill'}
              onClick=${replay ? props.onReplay : props.onRunStep}
            >
              ${replay ? '신호 다시 보기' : '이 단계 자동 실행'}
            </button>
          `}
          ${allDone && canWrite && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-walkthrough-keep"
              disabled=${missingGroupIds.length > 0}
              onClick=${props.onKeep}
            >
              연습 패치 남기기
            </button>
          `}
          ${practice === null && html`<button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            data-testid="pb-walkthrough-exit"
            onClick=${props.onExit}
          >
            연습 종료
          </button>`}
        </div>
      </div>
      <div className="pb-wt-copy" role="status" aria-atomic="true">
        ${practice === 'example'
          ? html`
              <p className="pb-wt-instr" data-testid="pb-wt-instruction">
                <strong>완성 예시</strong> 새 작업은 구현 그룹으로 갑니다. 구현자가 결과를 제출하면 작성자를 제외한 리뷰어에게 전달됩니다.
              </p>
            `
          : activeStep !== null
          ? html`
              <p className="pb-wt-instr" data-testid="pb-wt-instruction">
                <strong>${(activeStepIndex ?? 0) + 1}단계.</strong> ${activeStep.instruction}
              </p>
              <p className="pb-wt-why">${activeStep.rationale}</p>
            `
          : html`
              <p className="pb-wt-instr" data-testid="pb-wt-instruction">
                <strong>완료!</strong> ${track.shortLabel} 배선과 신호 경로를 확인했습니다.
              </p>
              <p
                className="pb-wt-why"
                data-testid=${canWrite && missingGroupIds.length > 0 ? 'pb-walkthrough-keep-blocked' : undefined}
              >
                ${doneCopy(props)}
              </p>
            `}
      </div>
    </section>
  `
}
