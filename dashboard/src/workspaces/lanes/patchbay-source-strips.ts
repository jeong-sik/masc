/**
 * The signal source cards on the top shelf: the workspace's own events, the patch's panels,
 * schedules, and the tools Keepers run.
 */

import type { MouseEvent as ReactMouseEvent, SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import {
  bayInPort,
  bayOutPort,
  foldButton,
  foldPorts,
  JackBay,
  type RackJacks,
  type StripLook,
} from './patchbay-jack-bay'
import { outJack, panelPorts } from '../../lib/patchbay-address'
import {
  humanToolName,
  shortJackLabel,
  shortPortLabel,
  type PatchbayCable,
  type PatchbayToolPort,
} from '../../patchbay/patchbay-model'
import {
  defaultPortsForTool,
  DOMAIN_CARD_TITLE,
  panelKey,
  mergeUnique,
  scheduleKey,
  toolKey,
  TOOLS_CARD_TITLE,
  wiredOutPortsFor,
  type BayPort,
} from './patchbay-rack-helpers'
import type { DomainSource, GoalSource } from './patchbay-shelf-modules'
import { inactiveOutput } from './patchbay-rack-status'

export interface DomainStripProps {
  readonly look: StripLook
  readonly jacks: RackJacks
  readonly viewing: boolean
  readonly cables: readonly PatchbayCable[]
  readonly sources: readonly DomainSource[]
  readonly goalSources: readonly GoalSource[]
  /** The goal source whose jacks the card lists. A wired jack of another one stays. */
  readonly selectedGoalSource: string
  readonly onSelectGoalSource: (address: string) => void
  readonly goalTitleById: ReadonlyMap<string, string>
}

export function domainBayPorts({ jacks, cables, sources }: Pick<DomainStripProps, 'jacks' | 'cables' | 'sources'>) {
  const allPorts: BayPort[] = []
  for (const dom of sources) {
    const key = dom.address
    for (const port of mergeUnique(dom.ports, wiredOutPortsFor(key, cables))) {
      const shown = bayOutPort(jacks.wired, key, port, shortJackLabel(outJack(key, port)), 'orange')
      if (shown.wired || !inactiveOutput(shown.jack, jacks.producedByJack)) allPorts.push(shown)
    }
  }
  return allPorts
}

export function DomainStrip(props: DomainStripProps) {
  const { look, jacks, viewing, goalSources, goalTitleById } = props
  const goalOptions = goalSources.filter((source) => source.offered)
  const selected = goalOptions.find((source) => source.address === props.selectedGoalSource) ?? goalOptions[0]
  const allPorts = domainBayPorts(props)
  for (const source of goalSources) {
    for (const jack of source.jacks) {
      const wired = jacks.wired.has(jack)
      if (!wired && (viewing || source !== selected) && jack !== jacks.armed) continue
      allPorts.push({ jack, label: shortJackLabel(jack), tone: 'orange', wired, dir: 'out' })
    }
  }
  const { visible, hiddenCount } = foldPorts(allPorts, jacks, {
    expanded: look.expanded, keepOne: true, keepWalkthroughTarget: true,
  })
  const wiredCount = allPorts.filter((p) => p.wired).length
  return html`
    <article
      className="pb-strip-card pb-strip-card--top"
      data-testid="pb-mod-domain"
      data-dimmed=${look.dimmed ? 'true' : 'false'}
      data-unused=${look.unused ? 'true' : 'false'}
    >
      <div className="pb-strip-body" data-pb-zone="top-control">
        <div className="pb-strip-kicker-row">
          <span className="pb-kicker">도메인</span>
          ${foldButton({ testId: 'pb-expand-domain', expanded: look.expanded, hiddenCount, onToggle: look.onToggle })}
        </div>
        <h2 className="pb-strip-title">${DOMAIN_CARD_TITLE}</h2>
        ${!viewing && goalOptions.length > 1 && html`
          <label>목표 신호원
            <select
              className="pb-select"
              value=${selected?.address}
              onChange=${(ev: SyntheticEvent<HTMLSelectElement>) => props.onSelectGoalSource(ev.currentTarget.value)}
            >
              ${goalOptions.map(({ address, id }) => {
                const title = id === null ? undefined : goalTitleById.get(id)
                const name = title && title !== id ? `${title} (${id})` : id ?? '모든 목표'
                return html`<option key=${address} value=${address}>${name}</option>`
              })}
            </select>
          </label>
        `}
        <p className="pb-strip-sub">
          ${wiredCount > 0 ? `연결 ${wiredCount}개` : '작업 · 검증 · 산출물'}
        </p>
      </div>
      <${JackBay} shelf="top" module=${DOMAIN_CARD_TITLE} inPorts=${[]} outPorts=${visible} jacks=${jacks} />
    </article>
  `
}

const PANEL_OUT_PORTS = [panelPorts.settled, panelPorts.degraded, 'all'] as const

export function panelBayPorts(id: string, wired: RackJacks['wired']) {
  const address = panelKey(id)
  const input = bayInPort(wired, address, panelPorts.input, shortPortLabel(panelPorts.input), 'blue')
  const out = PANEL_OUT_PORTS.map((port) => bayOutPort(wired, address, port, shortPortLabel(port), 'blue'))
  return { inPorts: [input], outPorts: out }
}

export function PanelStrip({ look, jacks, id }: {
  readonly look: StripLook
  readonly jacks: RackJacks
  readonly id: string
}) {
  const address = panelKey(id)
  const ports = panelBayPorts(id, jacks.wired)
  return html`
    <article className="pb-strip-card pb-strip-card--top" data-testid=${`pb-mod-${address}`}
      data-unused=${look.unused ? 'true' : 'false'} data-dimmed=${look.dimmed ? 'true' : 'false'}>
      <div className="pb-strip-body"><span className="pb-kicker">패널 심의</span><h2 className="pb-strip-title" title=${id}>${id}</h2></div>
      <${JackBay} shelf="top" module=${`패널 심의 ${id}`} ...${ports} jacks=${jacks} />
    </article>`
}

const SCHEDULE_OUT_PORTS = ['tick', 'all'] as const

export function scheduleBayPorts(id: string, wired: RackJacks['wired']) {
  const address = scheduleKey(id)
  return SCHEDULE_OUT_PORTS.map((port) => bayOutPort(wired, address, port, shortPortLabel(port), 'blue'))
}

export function ScheduleStrip({ look, jacks, id }: {
  readonly look: StripLook
  readonly jacks: RackJacks
  readonly id: string
}) {
  const address = scheduleKey(id)
  const outputs = scheduleBayPorts(id, jacks.wired)
  return html`
    <article className="pb-strip-card pb-strip-card--top" data-testid=${`pb-mod-${address}`}
      data-unused=${look.unused ? 'true' : 'false'} data-dimmed=${look.dimmed ? 'true' : 'false'}>
      <div className="pb-strip-body"><span className="pb-kicker">예약</span><h2 className="pb-strip-title" title=${id}>${id}</h2></div>
      <${JackBay} shelf="top" module=${`예약 ${id}`} inPorts=${[]} outPorts=${outputs} jacks=${jacks} />
    </article>`
}

export interface ToolsStripProps {
  readonly look: StripLook
  readonly jacks: RackJacks
  readonly viewing: boolean
  readonly cables: readonly PatchbayCable[]
  /** The tools whose jacks the card lists, after the search. */
  readonly tools: readonly PatchbayToolPort[]
  readonly wiredToolCount: number
  readonly toolCount: number
  readonly filter: string
  readonly onFilter: (next: string) => void
}

export function toolBayPorts({ tools, jacks, cables }: Pick<ToolsStripProps, 'tools' | 'jacks' | 'cables'>) {
  const allPorts: BayPort[] = []
  for (const tool of tools) {
    const key = toolKey(tool)
    const owner = humanToolName(tool.toolName)
    for (const port of mergeUnique(defaultPortsForTool(tool), wiredOutPortsFor(key, cables))) {
      const shown = bayOutPort(jacks.wired, key, port, shortPortLabel(port), 'ochre')
      if (port === 'called' && !shown.wired && inactiveOutput(shown.jack, jacks.producedByJack)) continue
      allPorts.push({ ...shown, owner })
    }
  }
  return allPorts
}

export function ToolsStrip(props: ToolsStripProps) {
  const { look, jacks, viewing } = props
  // The search narrows the 편집 shelf only, so it opens the card only there.
  const isFiltering = !viewing && props.filter.trim().length > 0
  const { visible, hiddenCount } = foldPorts(toolBayPorts(props), jacks, {
    expanded: look.expanded || isFiltering, keepOne: true, keepWalkthroughTarget: true,
  })
  return html`
    <article
      className="pb-strip-card pb-strip-card--top pb-strip-card--tools"
      data-testid="pb-mod-tools"
      data-dimmed=${look.dimmed ? 'true' : 'false'}
      data-unused=${look.unused ? 'true' : 'false'}
    >
      <div className="pb-strip-body" data-pb-zone="top-control">
        <div className="pb-strip-kicker-row">
          <h2 className="pb-tool-title">${TOOLS_CARD_TITLE}</h2>
          ${foldButton({
            testId: 'pb-expand-tools',
            expanded: look.expanded,
            hiddenCount,
            onToggle: look.onToggle,
            walkthroughTarget: jacks.walkthroughTarget === 'pb-expand-tools',
          })}
        </div>
        <details className="pb-tool-info" onClick=${(e: ReactMouseEvent<HTMLDetailsElement>) => e.stopPropagation()}>
          <summary>연결 ${props.wiredToolCount}/${props.toolCount}<span className="sr-only"> · 도구 설명</span></summary>
          <p>도구 선택은 Keeper 자율입니다. 연결한 출력에서 실행 결과만 받습니다.</p>
        </details>
        ${!viewing && (look.expanded || isFiltering) && html`
          <input
            type="search"
            className="pb-quiet-input"
            data-testid="pb-tool-filter"
            aria-label="도구 검색"
            placeholder="도구 이름 검색…"
            value=${props.filter}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => props.onFilter(e.currentTarget.value)}
          />
        `}
      </div>
      ${visible.length > 0
        ? html`<${JackBay} shelf="top" module=${TOOLS_CARD_TITLE} inPorts=${[]} outPorts=${visible} jacks=${jacks} />`
        : html`<div className="pb-bay pb-bay--top"><span className="pb-empty-note">일치하는 도구 없음</span></div>`}
    </article>
  `
}
