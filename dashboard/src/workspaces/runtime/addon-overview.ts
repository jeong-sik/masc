import { type ReactNode, type RefObject } from 'react'
import { html } from '../../lib/html'
import { formatTimestampKo } from '../../lib/format-time'
import { laneAddonCategoryLabel, readLaneAddonCategory } from '../../shell/lane-addon-menu'
import { readingCaption, readingValue } from './addon-instance-detail'
import { modulesOf, type RackModule, type Rack } from './addon-rack'
import { isServingWorker } from './types'
import './addon-overview.css'

export function purposeOf(module: RackModule) {
  if (module.workerHidden) return '이 계정에서는 실행 중인 작업의 세부 내용을 볼 수 없습니다.'
  if (module.description) return module.description
  if (module.instance) return ''
  return module.enabled === false ? '사용을 중지한 Add-on입니다.' : '실행 정보를 기다리고 있습니다.'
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
