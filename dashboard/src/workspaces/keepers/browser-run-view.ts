/** Draws a browser run: its steps down a rail, and each picture at the step that took it. */

import { useEffect, useState, type ReactNode } from 'react'
import { WorkspaceChatImage } from '../../components/chat/workspace-image'
import type { ImageHotspot } from '../../components/common/media-lightbox'
import { html } from '../../lib/html'
import { oneLine, type BrowserRun, type BrowserStep, type BrowserStop, type PictureClick, type StepPicture } from './browser-run'
import { ConnectorLabel } from './connector-result-cards'
import { TOOL_RESULT_MAX_PAGES_PER_BURST, type ToolResultState } from './tool-result-state'
import './browser-run.css'

// Twice the widest a picture is drawn, for a screen of two pixels to a point.
const PICTURE_MAX_PX = 1280

type StoredPicture = Extract<StepPicture, { readonly kind: 'stored' }>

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

function pageName(url: string): string {
  return oneLine(url.replace(/^https?:\/\//, ''))
}

function summaryLine({ steps, page }: BrowserRun): string {
  const pictures = steps.filter((step) => step.picture?.kind === 'stored').length
  return [
    `${steps.length}단계`,
    pictures > 0 && `화면 ${pictures}장`,
    page && (page.title ?? pageName(page.url)),
  ].filter(Boolean).join(' · ')
}

export function BrowserRunSummary({ run, tone, status, duration }: {
  readonly run: BrowserRun
  readonly tone: 'info' | 'warn' | 'ok' | 'bad'
  readonly status: string
  readonly duration: string | undefined
}) {
  const summary = summaryLine(run)
  return html`
    <summary className="kp-block-summary">
      <${ConnectorLabel} service="masc" operation="브라우저 실행" />
      <span className="kp-pill" data-tone=${tone}>
        ${typeof run.stop?.at === 'number' ? `${run.stop.at}단계에서 멈춤` : status}${duration ? ` · ${duration}` : ''}
      </span>
      <span className="kp-block-preview" title=${summary}>${summary}</span>
    </summary>
  `
}

function hotspot({ steps, element, xPercent, yPercent }: PictureClick): ImageHotspot {
  const text = steps.join('·')
  return {
    id: text, text, xPercent, yPercent, pointer: true,
    label: `${text}단계에서 누른 곳`, detail: element ?? undefined,
  }
}

function StopLines({ run, stop }: { readonly run: BrowserRun; readonly stop: BrowserStop }) {
  const skipped = run.steps.filter((step) => step.standing === 'skipped').length
  return html`
    ${stop.dialog && html`<p className="browser-run-note" data-tone="bad">대화상자 · ${stop.dialog}</p>`}
    ${stop.message && html`<p className="browser-run-note" data-tone="bad">${stop.message}</p>`}
    ${skipped > 0 && html`<p className="browser-run-note">뒤의 ${skipped}단계는 실행하지 않았습니다.</p>`}
  `
}

function Step({ run, step, children }: {
  readonly run: BrowserRun
  readonly step: BrowserStep
  readonly children?: ReactNode
}) {
  const isStop = run.stop?.at === step.number
  return html`
    <li className="browser-run-step" data-standing=${step.standing}>
      <span className="browser-run-number">${step.number}</span>
      <div className="browser-run-body">
        <div className="browser-run-line">
          <strong>${step.action}</strong>
          ${step.target && html`<code>${step.target}</code>`}
        </div>
        ${step.notes.map((note) => html`
          <p key=${note.text} className="browser-run-note" data-tone=${note.tone}>${note.text}</p>
        `)}
        ${step.picture?.kind === 'missing' && html`
          <p className="browser-run-note" data-tone="warn">
            화면을 남기지 못했습니다${step.picture.reason ? ` · ${step.picture.reason}` : ''}
          </p>
        `}
        ${children}
        ${isStop && html`<${StopLines} run=${run} stop=${run.stop} />`}
      </div>
    </li>
  `
}

export function BrowserRunView({ run, workspaceEpoch }: {
  readonly run: BrowserRun
  readonly workspaceEpoch: number
}) {
  const [openedStep, setOpenedStep] = useState<number | null>(null)
  const pictures = run.steps.flatMap(({ number, picture }) =>
    picture?.kind === 'stored' ? [{ number, picture }] : [])
  const select = (index: number) => setOpenedStep(pictures[index]?.number ?? null)
  const draw = (number: number, picture: StoredPicture) => {
    const place = [picture.title, picture.url && pageName(picture.url)].filter(Boolean).join(' · ')
    return html`
      <${WorkspaceChatImage}
        path=${picture.attachment.url}
        attachment=${picture.attachment}
        caption=${place || `${number}단계 화면`}
        hotspots=${picture.clicks.map(hotspot)}
        framed=${true}
        thumbnailMaxPx=${PICTURE_MAX_PX}
        workspaceEpoch=${workspaceEpoch}
        gallery=${{
          index: pictures.findIndex((each) => each.number === number),
          count: pictures.length,
          open: openedStep === number,
          select,
        }}
      />
    `
  }
  const isReadStop = run.stop?.at === 'after'
  // A picture taken last already names the page that the run ended on.
  const last = run.steps.at(-1)?.picture
  const isNamed = last?.kind === 'stored' && last.url === run.page?.url && last.title === run.page.title
  return html`
    <div className="browser-run">
      ${run.stop?.at === 'before' && html`<${StopLines} run=${run} stop=${run.stop} />`}
      <ol aria-label="브라우저 실행 단계">
        ${run.steps.map((step) => html`
          <${Step} key=${step.number} run=${run} step=${step}>
            ${step.picture?.kind === 'stored' && draw(step.number, step.picture)}
          <//>
        `)}
        ${(isReadStop || (run.page && !isNamed)) && html`
          <li className="browser-run-step" data-standing=${isReadStop ? 'stopped' : 'done'} data-last="true">
            <span className="browser-run-number" aria-hidden="true"></span>
            <div className="browser-run-body">
              <div className="browser-run-line">
                <strong>${isReadStop ? '마지막 페이지 읽기' : run.page?.title ?? '마지막 페이지'}</strong>
                ${run.page && html`<code>${pageName(run.page.url)}</code>`}
              </div>
              ${isReadStop && html`<${StopLines} run=${run} stop=${run.stop} />`}
            </div>
          </li>
        `}
      </ol>
    </div>
  `
}
