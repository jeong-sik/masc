import { type ReactNode, type RefObject } from 'react'
import { html } from '../../lib/html'
import { formatTimestampKo } from '../../lib/format-time'
import { laneAddonCategoryLabel, readLaneAddonCategory } from '../../shell/lane-addon-menu'
import { readingCaption, readingValue } from './addon-instance-detail'
import { modulesOf, type RackModule, type Rack } from './addon-rack'
import { isServingWorker } from './types'
import './addon-overview.css'

// Display copy only. The live worker's advertised capabilities and the signed-in
// session decide which controls can be used.
const purposes = new Map([
  ['browser-ego', '작업 공간에 연결한 브라우저의 탭과 현재 화면을 확인합니다.'],
  ['camera', '이 기기의 카메라를 미리 봅니다. 브라우저에서 직접 허용해야 영상이 보입니다.'],
  ['music-studio', '음악 프로젝트를 열어 연주를 편집하고 재생합니다.'],
  ['radio', '방송 채널의 편성, 출연자와 송출 상태를 확인합니다.'],
  ['trpg-table', '이야기의 배경을 정하고 참가자와 함께 역할극을 진행합니다.'],
  ['webhook', '외부 서비스에서 받은 이벤트와 응답을 주고받을 대상을 연결합니다.'],
  ['operator-quiz', '작업 기록으로 질문을 만듭니다. 만든 질문에는 승인 화면에서 답합니다.'],
  ['candle-appraiser', '완료한 목표의 평가 결과를 확인합니다. 보상 정산은 서버가 맡습니다.'],
  ['vst-phrase', '가장 최근에 소리로 만든 MIDI 구절과 이 컴퓨터의 재생 상태를 확인합니다.'],
])

export function purposeOf(module: RackModule) {
  const instance = module.instance
  if (module.workerHidden) return '이 계정에서는 실행 중인 작업의 세부 내용을 볼 수 없습니다.'
  if (!instance) return module.enabled === false ? '사용을 중지한 플러그인입니다.' : '실행 정보를 기다리고 있습니다.'
  return (purposes.get(instance.addon_id) ?? instance.package?.presentation?.description?.trim()) || ''
}

function serving(module: RackModule) {
  return module.enabled !== false && !module.workerHidden && module.instance && isServingWorker(module.instance)
}

export function lampOf(module: RackModule, stale: boolean) {
  return stale ? 'trouble' : module.lamp === 'on' && !serving(module) ? 'busy' : module.lamp
}

export function servingIds(rack: Rack) {
  return new Set(modulesOf(rack).filter(serving).map(member => member.id))
}

export function roleOf(module: RackModule, rack: Rack, active = servingIds(rack)) {
  if (!serving(module)) return ''
  const inputs = new Set<string>(), outputs = new Set<string>()
  for (const wire of rack.cables) {
    if (wire.kind !== 'lane_output' || wire.state !== 'connected' || !wire.fromModuleId) continue
    if (!active.has(wire.fromModuleId) || !active.has(wire.toModuleId)) continue
    if (wire.toModuleId === module.id) inputs.add(wire.fromModuleId)
    if (wire.fromModuleId === module.id) outputs.add(wire.toModuleId)
  }
  const labels = []
  if (inputs.size) labels.push(`입력 연결 ${inputs.size}곳`)
  if (outputs.size) labels.push(`출력 연결 ${outputs.size}곳`)
  return labels.join(' · ')
}

export function status(module: RackModule) {
  if (module.workerHidden) return '상세 보기 제한'
  if (module.application === 'cleaning' || module.instance?.stopping || module.instance?.phase.kind === 'detaching') return '종료 중'
  if (module.lamp === 'trouble' || module.application === 'failed') return '확인 필요'
  if (module.enabled === false) return '사용 중지'
  if (module.application === 'starting') return '시작 중'
  if (serving(module)) return '실행 중'
  return module.live ? '준비 중' : '실행 대기'
}

function highlights(module: RackModule, rows: readonly Record<string, unknown>[]) {
  const instance = module.instance
  if (!instance || !serving(module)) return []
  const result: { title: string; value: string; at: number }[] = []
  for (const spec of instance.package?.presentation?.readings ?? []) {
    if (result.length === 3) break
    if (spec.format === 'json' || spec.format === 'url') continue
    let latest: Record<string, unknown> | null = null
    let at = -Infinity
    for (const row of rows) {
      if (row.kind !== 'value' || row.lane_id !== `${instance.instance_id}/${spec.lane_id}` || typeof row.observed_at !== 'number'
        || !Number.isFinite(row.observed_at) || row.observed_at <= at) continue
      latest = row
      at = row.observed_at
    }
    if (latest) {
      const value = readingValue(spec, latest.fields)
      const { label, suffix } = readingCaption(spec)
      if (value.kind === 'value') result.push({ title: label, value: value.text + suffix, at })
    }
  }
  return result
}

export function AddonOverview({ module, rack, rows, stale, title, settings, actions }: {
  readonly module: RackModule
  readonly rack: Rack
  readonly rows: readonly Record<string, unknown>[]
  readonly stale: boolean
  readonly title?: string
  readonly settings: boolean
  readonly actions: ReactNode
}) {
  const role = stale ? '' : roleOf(module, rack)
  const category = laneAddonCategoryLabel(readLaneAddonCategory(module.uiCategory))
  const summary = purposeOf(module)
  const facts = settings || module.browser || stale ? [] : highlights(module, rows)
  const commonTime = facts[0]?.at
  const oneReading = commonTime !== undefined && facts.every(item => item.at === commonTime)
  return html`
    <header className="la-overview" data-lamp=${lampOf(module, stale)} data-testid="addon-overview">
      <div className="la-topline">
        <span>${category}${role && ` · ${role}`}</span>
        <span className="la-state">${stale ? '갱신 실패' : status(module)}</span>
      </div>
      <h2>${title || module.title}${settings ? ' 설정' : ''}</h2>
      ${summary && html`<p>${summary}</p>`}
      ${module.reasons.length > 0 && html`<div className="la-notice" role="status">
        ${module.reasons.map(reason => html`<p key=${reason}>${reason}</p>`)}
      </div>`}
      ${facts.length > 0 && html`
        <dl className="la-facts">
          ${facts.map(({ title, value, at }, i) => html`<div key=${i}>
            <dt>${title}</dt><dd>${value}</dd>${!oneReading && html`<small>${formatTimestampKo(at)} 기준</small>`}
          </div>`)}
        </dl>`}
      ${oneReading && html`<small>${formatTimestampKo(commonTime)} 기준</small>`}
      ${actions}
    </header>
  `
}

interface SectionProps {
  readonly title: string
  readonly hint: string
  readonly opened?: boolean
  readonly panel?: RefObject<HTMLDetailsElement | null>
  readonly children: ReactNode
}

export function AddonSection({ title, hint, opened, panel, children }: SectionProps) {
  return html`
    <details className="la-fold" ref=${panel} open=${opened}>
      <summary><span><b>${title}</b><small>${hint}</small></span></summary>
      <div className="la-body">${children}</div>
    </details>
  `
}
