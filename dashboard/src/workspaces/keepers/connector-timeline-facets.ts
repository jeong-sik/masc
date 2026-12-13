import { useState } from 'react'
import { Cable, Check, Clock3, FolderGit2, Layers3, ListTodo, Webhook } from 'lucide-react'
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
  tenant: Layers3, project: FolderGit2, installation: Webhook, binding: Webhook, task: ListTodo, patch: Cable,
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
          <h3>${title}</h3>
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

export function HourPicker({ counts, selected, choose }: {
  readonly counts: readonly number[]
  readonly selected?: number
  readonly choose: (hour: number | undefined) => void
}) {
  const peak = Math.max(...counts)
  if (!peak && selected === undefined) return null
  return html`
    <div className="ct-hours" role="group" aria-label="시간대별 활동">
      <div><${Clock3} size=${14} aria-hidden="true" /> 현지 시간 · ${Intl.DateTimeFormat().resolvedOptions().timeZone}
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
