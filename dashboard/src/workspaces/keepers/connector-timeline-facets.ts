import { useState } from 'react'
import { Cable, Check, Clock3, Cloud, FolderGit2, Layers3, ListTodo, Target, UserRound, Webhook } from 'lucide-react'
import { html } from '../../lib/html'
import { scopeGroups, type ActivityScope } from './connector-timeline-scope'
import type { TimelineRow } from './connector-timeline-model'

export function scopeIndex(rows: readonly TimelineRow[]) {
  const index = new Map<string, { scope: ActivityScope; count: number }>()
  for (const row of rows) {
    for (const scope of row.scopes) {
      const seen = index.get(scope.key)
      if (seen) seen.count++
      else index.set(scope.key, { scope, count: 1 })
    }
  }
  return index
}

export function scopeName(scope: ActivityScope, services: ReadonlyMap<string, string>) {
  const origin = scope.service ? services.get(scope.service) ?? scope.service : scopeGroups[scope.group]
  return origin + ' · ' + scope.label
}

export const scopeIcons = {
  tenant: Layers3, account: UserRound, project: FolderGit2, installation: Webhook, binding: Webhook, eventSource: Cloud, task: ListTodo, goal: Target, patch: Cable,
} satisfies Record<ActivityScope['group'], typeof Layers3>

interface ScopePickerProps {
  readonly index: ReturnType<typeof scopeIndex>
  readonly services: ReadonlyMap<string, string>
  readonly needle: string
  readonly selected: readonly string[]
  readonly toggle: (key: string) => void
}

export function ScopePicker({ index, services, needle, selected, toggle }: ScopePickerProps) {
  const pageSize = 32
  const [limits, setLimits] = useState<Record<string, number>>({})
  const match = needle.trim().normalize('NFC').toLowerCase()
  const picked = new Set(selected)
  const options = Array.from(index.values()).filter(({ scope }) =>
    (scopeGroups[scope.group] + ' ' + (scope.service ? scopeName(scope, services) : scope.label))
      .normalize('NFC').toLowerCase().includes(match))
  return html`
    <div className="ct-scope-options">
      <p>선택한 범위 중 하나에 속하는 활동을 모아 봅니다. 건수는 불러온 기록 기준입니다.</p>
      ${Object.entries(scopeGroups).map(([key, title]) => {
        const items = options.filter(({ scope }) => scope.group === key)
        if (!items.length) return null
        const limit = limits[key] ?? pageSize
        return html`<section key=${key}>
          <h2>${title}</h2>
          <div className="ct-choices">
            ${items.slice(0, limit).map(({ scope, count }) => html`
              <button key=${scope.key} type="button" aria-pressed=${picked.has(scope.key)}
                aria-label=${scopeName(scope, services)} onClick=${() => toggle(scope.key)}>
                <${scopeIcons[scope.group]} size=${15} aria-hidden="true" />
                <bdi>${scope.service ? scopeName(scope, services) : scope.label}</bdi>
                <small aria-hidden="true">${count.toLocaleString()}</small>
                ${picked.has(scope.key) && html`<${Check} size=${15} aria-hidden="true" />`}
              </button>`)}
            ${items.length > limit && html`<button type="button"
              onClick=${() => setLimits(prev => ({ ...prev, [key]: limit + pageSize }))}>
              ${title} 더 보기 · ${(items.length - limit).toLocaleString()}개 남음
            </button>`}
          </div>
        </section>`
      })}
      ${!options.length && html`<p role="status">${index.size ? '일치하는 범위가 없습니다.' : '기록에서 확인한 범위가 없습니다.'}</p>`}
    </div>`
}

export function hourLabel(hour: number) {
  const two = String(hour).padStart(2, '0')
  return two + ':00–' + two + ':59'
}

export const displayZone = new Intl.DateTimeFormat().resolvedOptions().timeZone

export function HourSummary({ counts, selected, open, panelId, toggle }: {
  readonly counts: readonly number[]
  readonly selected?: number
  readonly open: boolean
  readonly panelId: string
  readonly toggle: (button: HTMLButtonElement) => void
}) {
  const peak = Math.max(...counts)
  if (!peak) return null
  const title = `${displayZone} · 시간대별 활동 · 막대를 펼쳐 시간대를 고르세요`
  return html`
    <button className="ct-hour-summary" type="button" aria-label="시간대별 활동 열기"
      aria-expanded=${open} aria-controls=${open ? panelId : undefined} title=${title}
      onClick=${(event: { currentTarget: HTMLButtonElement }) => toggle(event.currentTarget)}>
      <small>00</small>
      <span className="ct-mini-hours" aria-hidden="true">
        ${counts.map((count, hour) => html`<i key=${hour} title=${hourLabel(hour) + ' · ' + count.toLocaleString() + '건'}
          data-selected=${selected === hour} data-empty=${!count}
          style=${{ height: count / peak * 100 + '%' }} />`)}
      </span>
      <small>23시</small>
    </button>`
}

export function HourPicker({ counts, selected, choose }: {
  readonly counts: readonly number[]
  readonly selected?: number
  readonly choose: (hour: number | undefined) => void
}) {
  const peak = Math.max(...counts)
  if (!peak && selected === undefined) return null
  return html`
    <div className="ct-hours" role="group" aria-label="시간대별 활동">
      <div><${Clock3} size=${14} aria-hidden="true" /> 현지 시간 · ${displayZone}
        ${selected !== undefined && html`<button type="button" onClick=${() => choose(undefined)}>모든 시간</button>`}
      </div>
      <div className="ct-hour-bars">
        ${counts.map((count, hour) => {
          const description = hourLabel(hour) + ' · ' + count.toLocaleString() + '건'
          return html`<button type="button" key=${hour} aria-pressed=${selected === hour}
            aria-label=${description} title=${description} disabled=${!count && selected !== hour}
            onClick=${() => choose(selected === hour ? undefined : hour)}>
            <span style=${{ height: peak ? count / peak * 100 + '%' : 0 }}></span>
            <small>${String(hour).padStart(2, '0')}</small>
          </button>`
        })}
      </div>
    </div>`
}
