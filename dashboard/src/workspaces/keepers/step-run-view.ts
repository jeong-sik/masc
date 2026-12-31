/** Draws a run: its steps down a rail, and each picture at the step that took it. */

import { useEffect, useState, type ReactNode } from 'react'
import { WorkspaceChatImage } from '../../components/chat/workspace-image'
import type { ImageHotspot } from '../../components/common/media-lightbox'
import { html } from '../../lib/html'
import { ConnectorLabel } from './connector-result-cards'
import type { PictureMark, RunStep, RunStop, StepPicture, StepRun } from './step-run'
import { TOOL_RESULT_MAX_PAGES_PER_BURST, type ToolResultState } from './tool-result-state'
import './step-run.css'

// Twice the widest a picture is drawn, for a screen of two pixels to a point.
const PICTURE_MAX_PX = 1280

type StoredPicture = Extract<StepPicture, { readonly kind: 'stored' }>
/** The step that a picture is of, or the end of the run. */
type TakenAt = number | 'end'

/** Reads the rest of an answer that has its first page only: a run is known from
 *  its whole answer. True while the rest is on its way. */
export function useWholeAnswer(
  state: ToolResultState | null | undefined,
  isShown: boolean,
  readOn: (maxPages: number) => void,
): boolean {
  const hasRest = isShown && state?.status === 'loaded' && state.eof === false
    && !state.isBinary && !state.loadMoreError
  const isUnread = hasRest && state.pagesLoaded === 1 && !state.loadingMore
  useEffect(() => {
    if (isUnread) readOn(TOOL_RESULT_MAX_PAGES_PER_BURST)
  }, [isUnread])
  return isUnread || (hasRest && state.loadingMore === true)
}

/** Every picture that a run has, in the order that it took them. */
function storedPictures({ steps, end }: StepRun): readonly { readonly at: TakenAt; readonly picture: StoredPicture }[] {
  const taken = (at: TakenAt, picture: StepPicture | null | undefined) =>
    (picture?.kind === 'stored' ? [{ at, picture }] : [])
  return [...steps.flatMap(({ number, picture }) => taken(number, picture)), ...taken('end', end?.picture)]
}

function summaryLine(run: StepRun): string {
  const pictures = storedPictures(run).length
  return [
    run.steps.length > 0 && `${run.steps.length}단계`,
    pictures > 0 && `화면 ${pictures}장`,
    run.place,
  ].filter(Boolean).join(' · ')
}

export function StepRunSummary({ run, tone, status, duration }: {
  readonly run: StepRun
  readonly tone: 'info' | 'warn' | 'ok' | 'bad'
  readonly status: string
  readonly duration: string | undefined
}) {
  const summary = summaryLine(run)
  // A tool that says how far it came has answered, so its call is recorded as one that went well.
  const stoppedAt = typeof run.stop?.at === 'number' ? run.stop.at : null
  return html`
    <summary className="kp-block-summary">
      <${ConnectorLabel} service="masc" operation=${run.name} />
      <span className="kp-pill" data-tone=${stoppedAt === null ? tone : 'bad'}>
        ${stoppedAt === null ? status : `${stoppedAt}단계에서 멈춤`}${duration ? ` · ${duration}` : ''}
      </span>
      <span className="kp-block-preview" title=${summary}>${summary}</span>
    </summary>
  `
}

function hotspot({ steps, element, xPercent, yPercent }: PictureMark, run: StepRun): ImageHotspot {
  const text = steps.join('·')
  const actions = new Set(steps.map((number) => run.steps[number - 1]?.action))
  return {
    id: text, text, xPercent, yPercent, pointer: true,
    label: `${text}단계 ${[...actions].join(', ')}`, detail: element ?? undefined,
  }
}

function StopLines({ run, stop }: { readonly run: StepRun; readonly stop: RunStop }) {
  const skipped = run.steps.filter((step) => step.standing === 'skipped').length
  return html`
    ${stop.dialog && html`<p className="step-run-note" data-tone="bad">대화상자 · ${stop.dialog}</p>`}
    ${stop.message && html`<p className="step-run-note" data-tone="bad">${stop.message}</p>`}
    ${skipped > 0 && html`<p className="step-run-note">뒤의 ${skipped}단계는 실행하지 않았습니다.</p>`}
  `
}

function Line({ title, detail }: { readonly title: string; readonly detail: string | null }) {
  return html`
    <div className="step-run-line">
      <strong>${title}</strong>
      ${detail && html`<code>${detail}</code>`}
    </div>
  `
}

function MissingPicture({ picture }: { readonly picture: StepPicture | null }) {
  return picture?.kind === 'missing' && html`
    <p className="step-run-note" data-tone="warn">
      화면을 남기지 못했습니다${picture.reason ? ` · ${picture.reason}` : ''}
    </p>
  `
}

function Step({ run, step, children }: {
  readonly run: StepRun
  readonly step: RunStep
  readonly children?: ReactNode
}) {
  return html`
    <li className="step-run-step" data-standing=${step.standing}>
      <span className="step-run-number">${step.number}</span>
      <div className="step-run-body">
        <${Line} title=${step.action} detail=${step.target} />
        ${step.notes.map((note) => html`
          <p key=${note.text} className="step-run-note" data-tone=${note.tone}>${note.text}</p>
        `)}
        <${MissingPicture} picture=${step.picture} />
        ${children}
        ${run.stop?.at === step.number && html`<${StopLines} run=${run} stop=${run.stop} />`}
      </div>
    </li>
  `
}

export function StepRunView({ run, workspaceEpoch }: {
  readonly run: StepRun
  readonly workspaceEpoch: number
}) {
  const [opened, setOpened] = useState<TakenAt | null>(null)
  const pictures = storedPictures(run)
  const select = (index: number) => setOpened(pictures[index]?.at ?? null)
  const draw = (at: TakenAt) => {
    const index = pictures.findIndex((each) => each.at === at)
    const picture = pictures[index]?.picture
    return picture && html`
      <${WorkspaceChatImage}
        path=${picture.attachment.url}
        attachment=${picture.attachment}
        caption=${picture.place ?? (at === 'end' ? '마지막 화면' : `${at}단계 화면`)}
        hotspots=${picture.marks.map((mark) => hotspot(mark, run))}
        framed=${true}
        thumbnailMaxPx=${PICTURE_MAX_PX}
        workspaceEpoch=${workspaceEpoch}
        gallery=${{ index, count: pictures.length, open: opened === at, select }}
      />
    `
  }
  const isEndUnread = run.stop?.at === 'after'
  return html`
    <div className="step-run">
      ${run.stop?.at === 'before' && html`<${StopLines} run=${run} stop=${run.stop} />`}
      <ol aria-label=${`${run.name} 단계`}>
        ${run.steps.map((step) => html`
          <${Step} key=${step.number} run=${run} step=${step}>${draw(step.number)}<//>
        `)}
        ${run.end && html`
          <li className="step-run-step" data-standing=${isEndUnread ? 'stopped' : 'done'} data-last="true">
            <span className="step-run-number" aria-hidden="true"></span>
            <div className="step-run-body">
              <${Line} title=${run.end.title} detail=${run.end.detail} />
              <${MissingPicture} picture=${run.end.picture} />
              ${draw('end')}
              ${isEndUnread && html`<${StopLines} run=${run} stop=${run.stop} />`}
            </div>
          </li>
        `}
      </ol>
    </div>
  `
}
