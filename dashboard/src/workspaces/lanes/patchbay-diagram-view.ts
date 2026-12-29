/**
 * The patch flowchart on screen (RFC a-patch-draws-itself-as-a-flowchart D2): the text `patchDiagram` writes,
 * drawn by the shared Pele canvas.
 *
 * `PatchDiagram` draws a patch with the layout the server made of that same document. `RackDiagram` gets that
 * layout the way the rack's stages do: a patch as the server sent it carries one, and an edited one is sent to
 * the server and drawn from the answer. `FoldedDiagram` draws only once its fold is opened, so a list of patches
 * or a sheet asks Pele and the server for nothing until someone looks.
 *
 * A patch drawn with its cables' states (D3) colours each line by its state and names the colours below the
 * picture. The states are not in the text, so a change of state repaints the picture without Pele.
 */

import './patchbay-diagram-view.css'
import { useMemo, useState, type ReactNode } from 'react'
import { PeleCanvas } from '../../components/common/pele-canvas'
import { html } from '../../lib/html'
import { diagramEdgeId, diagramEdgeIds, patchDiagram, type PatchDiagramOverview } from './patchbay-diagram'
import { loopOf, LoopNotice } from './patchbay-loop-notice'
import { cableFlowStateLabel, type CableFlowState, type PatchbayPatch, type PatchbayRackLayout } from '../../patchbay/patchbay-model'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'
import { slackChannelNames, useSlackAppChannels } from './patchbay-slack-channels'
import { useStageReading } from './patchbay-stage-reading'

/**
 * The rack's colour for a line in each state. The server could not read the record of a line `unknown`, so
 * nothing is said of it and it keeps the picture's own line colour, a grey. Every other state therefore takes a
 * colour away from that grey: `silent` takes the rack's text colour, not its muted grey, which reads the same.
 *
 * On the shelf a cord's colour says its kind of signal; here a line's colour says its state. The picture has
 * no other free mark for state: its dashes are gates and its thick lines are rejections going back.
 */
const FLOW_STATE_INK: Readonly<Record<CableFlowState, string | null>> = {
  live: '--pb-orange',
  warm: '--pb-blue',
  standby: '--pb-green',
  undelivered: '--pb-ochre',
  blocked: '--pb-closed',
  silent: '--pb-ink',
  unknown: null,
}

/** The legend's order: what moves, then what waits, then what cannot pass, then what is not known. */
const LEGEND_ORDER: readonly CableFlowState[] = ['live', 'warm', 'standby', 'undelivered', 'blocked', 'silent', 'unknown']

/** The colour of each drawn line whose cable has a state, and the cables in each state, in layout order. */
export function diagramInk(
  layout: Pick<PatchbayRackLayout, 'cables'>,
  states: ReadonlyMap<string, CableFlowState>,
  overview?: Pick<PatchDiagramOverview, 'cableIds'>,
) {
  const edgeColors = new Map<string, string>()
  const cables = new Map<CableFlowState, string[]>()
  for (const [cableId, edgeId] of diagramEdgeIds(layout)) {
    const state = states.get(cableId)
    if (state === undefined) continue
    cables.set(state, [...(cables.get(state) ?? []), cableId])
    const ink = FLOW_STATE_INK[state]
    if (!overview && ink !== null) edgeColors.set(edgeId, ink)
  }
  // A single busy cable must not make a whole bundle look busy. Keep
  // the legend in cable order and colour only unanimous sets of lines.
  let mixed = 0
  overview?.cableIds.forEach((ids, index) => {
    const statuses = new Set(ids.map((id) => states.get(id)))
    if (statuses.size > 1) {
      mixed += 1
      return
    }
    const [state] = statuses
    if (state === undefined) return
    const ink = FLOW_STATE_INK[state]
    if (ink !== null) edgeColors.set(diagramEdgeId(index), ink)
  })
  return { edgeColors, cables, mixed }
}

/** Each state shown, its colour and its lines. The colour is for the eye; the words carry the same for anyone. */
function DiagramLegend(props: { readonly cables: ReadonlyMap<CableFlowState, readonly string[]> }) {
  if (props.cables.size === 0) return null
  return html`
    <ul className="pb-diagram-legend" aria-label="선 색" data-testid="pb-diagram-legend">
      ${LEGEND_ORDER.flatMap((state) => {
        const ids = props.cables.get(state)
        if (ids === undefined) return []
        const ink = FLOW_STATE_INK[state]
        return [html`
          <li key=${state} data-state=${state}>
            <span className="pb-diagram-swatch" data-ink=${ink ?? 'line'} aria-hidden="true"
              style=${{ background: ink === null ? 'var(--fg-3)' : `var(${ink})` }}></span>
            ${cableFlowStateLabel(state)} ${ids.length}줄<span className="sr-only">: ${ids.join(', ')}</span>
          </li>
        `]
      })}
    </ul>
  `
}

function DiagramNote(props: { readonly text: string; readonly alert: boolean; readonly testId: string }) {
  return html`
    <p
      className=${props.alert ? 'ap-error' : 'pb-diagram-note'}
      role=${props.alert ? 'alert' : 'status'}
      data-testid=${props.testId}
    >${props.text}</p>
  `
}

export function PatchDiagram(props: {
  readonly patch: PatchbayPatch
  /** The server's layout of this patch; absent when it sent none. */
  readonly layout: PatchbayRackLayout | undefined
  readonly groupNameById: ReadonlyMap<string, string>
  /** Each cable's state, to colour its line; absent where the picture says nothing of states. */
  readonly states?: ReadonlyMap<string, CableFlowState>
}) {
  const { patch, layout } = props
  const [individual, setIndividual] = useState(false)
  const slackChannels = useSlackAppChannels(patch.cables)
  const channelNamesFor = useMemo(() => slackChannelNames(slackChannels), [slackChannels])
  if (layout === undefined) {
    return html`<${DiagramNote}
      text="서버가 이 패치의 단 배치를 보내지 않아 그림을 그릴 수 없습니다."
      alert=${false}
      testId="pb-diagram-no-layout"
    />`
  }
  const diagram = patchDiagram(patch, layout, props.groupNameById, channelNamesFor)
  switch (diagram.kind) {
    case 'text': {
      const { overview } = diagram
      const grouped = overview !== null && !individual
      const { text: source, drawing } = grouped ? overview : diagram
      const ink = props.states === undefined ? null : diagramInk(layout, props.states, grouped ? overview : undefined)
      const filename = `masc-patch-${patch.id}${grouped ? '-overview' : ''}`
      return html`
        <div className="pb-diagram-figure">
          <div className="pb-diagram-options">
            ${drawing && html`<span className="pb-diagram-note">↩ 같은 모듈로 돌아오는 받음 잭</span>`}
            ${overview && html`
              <div className="pb-diagram-modes" role="group" aria-label="선 표시 방식">
                <button type="button" className="pc-btn" aria-pressed=${grouped} onClick=${() => setIndividual(false)}>
                  연결 묶음 ${overview.cableIds.length}
                </button>
                <button type="button" className="pc-btn" aria-pressed=${!grouped} onClick=${() => setIndividual(true)}>
                  개별 케이블 ${layout.cables.length}
                </button>
              </div>
            `}
            <a
              className="pc-btn"
              download=${`${filename}.mmd`}
              href=${`data:text/plain;charset=utf-8,${encodeURIComponent(source)}`}
            >Mermaid 파일 저장</a>
          </div>
          <${PeleCanvas}
            key=${filename}
            source=${source}
            drawing=${drawing}
            edgeColors=${ink?.edgeColors}
            filename=${`${filename}.svg`}
            label=${`${patch.name || patch.id} 흐름 그림 · ${grouped ? '연결 묶음' : '개별 케이블'}`}
          />
          ${ink !== null && html`
            <${DiagramLegend} cables=${ink.cables} />
            ${ink.mixed > 0 && html`<p className="pb-diagram-note">
              여러 상태가 섞인 묶음 ${ink.mixed}개는 회색입니다. 개별 케이블을 펼쳐 각 선의 상태를 확인하세요.
            </p>`}
          `}
        </div>
      `
    }
    case 'layout_mismatch':
      return html`<${DiagramNote}
        text=${`단 배치가 케이블 ${diagram.cableId}와 맞지 않아 그림을 그릴 수 없습니다. 새로고침한 뒤 다시 보세요.`}
        alert=${true}
        testId="pb-diagram-mismatch"
      />`
  }
}

export function RackDiagram(props: {
  readonly patch: PatchbayPatch | null
  readonly edited: boolean
  readonly viewDraft: PatchbayTransport['viewDraft']
  readonly groupNameById: ReadonlyMap<string, string>
  /** The rack's cable states, for the patch it holds now. */
  readonly states?: ReadonlyMap<string, CableFlowState>
}) {
  const reading = useStageReading(props.patch, props.edited, props.viewDraft)
  const body = (() => {
    switch (reading.kind) {
      case 'none':
        return html`<${DiagramNote} text="패치를 고르면 흐름 그림이 보입니다." alert=${false} testId="pb-diagram-empty" />`
      case 'reading':
        return html`<${DiagramNote} text="단 배치를 읽는 중…" alert=${false} testId="pb-diagram-reading" />`
      case 'refused':
        return html`<${DiagramNote}
          text=${`지금 초안은 패치로 읽히지 않아 그림을 그릴 수 없습니다: ${reading.reason}`}
          alert=${true}
          testId="pb-diagram-refused"
        />`
      case 'failed':
        return html`<${DiagramNote} text=${`단 배치를 읽지 못했습니다: ${reading.message}`} alert=${true} testId="pb-diagram-failed" />`
      case 'unreadable':
        return html`<${DiagramNote}
          text="저장하지 않은 변경은 저장한 뒤에 그림으로 볼 수 있습니다."
          alert=${false}
          testId="pb-diagram-unreadable"
        />`
      case 'drawn': {
        // The patch drawn is the document the server answered for, an edited one included, so its loop is that
        // document's, as on the stages.
        const loop = loopOf(reading.patch)
        return html`
          ${reading.behind && html`<${DiagramNote} text="바뀐 초안의 단 배치를 읽는 중…" alert=${false} testId="pb-diagram-behind" />`}
          ${loop !== null && html`<${LoopNotice} patch=${reading.patch} steps=${loop} groupNameById=${props.groupNameById} />`}
          <${PatchDiagram}
            patch=${reading.patch}
            layout=${reading.layout}
            groupNameById=${props.groupNameById}
            states=${reading.behind ? undefined : props.states}
          />
        `
      }
    }
  })()
  const busy = reading.kind === 'reading' || (reading.kind === 'drawn' && reading.behind)
  return html`
    <section className="pb-diagram" data-testid="pb-diagram" aria-label="흐름 그림" aria-busy=${busy}>${body}</section>
  `
}

export function FoldedDiagram(props: {
  /** Whose picture it is, read out after the fold's name so a list of folds is told apart. */
  readonly name: string
  readonly className: string
  readonly testId: string
  readonly draw: () => ReactNode
}) {
  const [open, setOpen] = useState(false)
  return html`
    <details
      className=${props.className}
      data-testid=${props.testId}
      open=${open}
      onToggle=${(event: { readonly currentTarget: HTMLDetailsElement }) => setOpen(event.currentTarget.open)}
    >
      <summary>흐름 그림<span className="sr-only"> · ${props.name}</span></summary>
      ${open && props.draw()}
    </details>
  `
}
