import { useId, useMemo, useState, type ChangeEvent } from 'react'
import { html } from '../../../lib/html'
import { panelPorts } from '../../../lib/patchbay-address'
import { gateLeaves } from '../../../patchbay/patchbay-gate'
import {
  parseFilterExpr, parseInJack, parseOutJack, shortPortLabel, WAKE_OPTIONS,
  type LaneArchetype, type PatchbayPatch, type PatchbayWakeMode,
} from '../../../patchbay/patchbay-model'
import { patchbayCoursePath } from '../../../routes/paths'
import { panelPart, recipes, type Part, type Recipe } from '../recipes/catalog'
import { activity } from './activity'

const features = {
  switch: '판정 분기',
  goal: '목표 필터',
  phase: '목표 단계 조건',
  idle: '그룹 대기 인원 조건',
  clear: '승인 대기 없음 조건',
  group: '그룹 수신',
  approval: '도구 승인 알림',
  result: '도구 결과 알림',
  run: '도구 실행 입력',
  addon: 'Add-on 출력',
  action: 'Add-on 동작 요청',
  connector: '커넥터 메시지 수신',
  panel: `패널 · ${shortPortLabel(panelPorts.input)}`,
  panelSettled: `패널 · ${shortPortLabel(panelPorts.settled)}`,
  panelDegraded: `패널 · ${shortPortLabel(panelPorts.degraded)}`,
  walk: 'Walk 실행 입력',
  schedule: '예약 신호',
} as const
type Feature = keyof typeof features
type Filter = Feature | PatchbayWakeMode
const featureKeys = Object.keys(features) as Feature[]
const filters: readonly Filter[] = [...featureKeys, ...WAKE_OPTIONS.map(o => o.mode)]
const kinds: Record<LaneArchetype, string> = { goal: '목표', pipeline: '파이프라인', solo: '단독', watch: '신호 반응' }

// These are separate questions. Planning to use a model or tool does
// not imply that a cable in the starting exercise calls it.
const guidance: Partial<Record<Feature, readonly [Part, string]>> = {
  panel: [panelPart, '패치 안에서 모델 호출을 연결합니다. 여러 응답을 모아 비교할 수 있습니다. 게시판 알림만으로 모델이 호출되지는 않습니다.'],
  panelSettled: [panelPart, '출력에 지정한 답, 응답 목록 또는 비교 결과를 받는 선입니다. 패널의 전체 출력에 연결한 선도 포함합니다.'],
  panelDegraded: [panelPart, '출력에 지정한 결과가 없을 때 실패 사유를 받는 선입니다. 패널의 전체 출력에 연결한 선도 포함합니다.'],
  walk: ['Walk', '업무에서 Walk가 필요해도 실행 요청을 보내는 입력은 따로 연결해야 합니다.'],
  run: ['도구', '성공·실패를 듣는 선과 호출을 실행하는 선은 다릅니다. 실제 실행은 권한과 심판을 확인하세요.'],
  action: ['Add-on', '출력 변화를 듣는 선은 설치한 Add-on에 작업을 요청하지 않습니다.'],
}

function wiring(patch: PatchbayPatch) {
  const uses = new Set<Filter>()
  for (const cable of patch.cables) {
    const from = parseOutJack(cable.fromJack)
    const to = parseInJack(cable.toJack)
    if (!from || !to) return null
    uses.add(cable.wake)
    const { kind } = parseFilterExpr(cable.whenFilter)
    if (kind === 'goal' || kind === 'group_goals') uses.add('goal')
    // An absent condition parses as the constant true. An unreadable one has no leaves.
    const conditions = gateLeaves(cable.gate)
    if (!conditions.length) return null
    for (const gate of conditions) {
      if (gate.kind === 'group_has_idle') uses.add('idle')
      if (gate.kind === 'goal_phase') uses.add('phase')
      if (gate.kind === 'approval_clear') uses.add('clear')
    }
    if (to.target.kind === 'group') uses.add('group')
    switch (from.port.kind) {
      case 'panel_settled': uses.add('panelSettled'); break
      case 'panel_degraded': uses.add('panelDegraded'); break
      case 'all':
        if (from.owner.kind === 'panel') {
          uses.add('panelSettled')
          uses.add('panelDegraded')
        }
        break
      case 'switch_branch': uses.add('switch'); break
      case 'approval_requested': case 'approval_approved': case 'approval_rejected': uses.add('approval'); break
      case 'tool_succeeded': case 'tool_failed': uses.add('result'); break
      case 'addon_output': uses.add('addon'); break
      case 'connector_message': uses.add('connector'); break
      case 'schedule_tick': uses.add('schedule'); break
    }
    switch (to.port.kind) {
      case 'panel_deliberate': uses.add('panel'); break
      case 'tool_run': uses.add('run'); break
      case 'addon_act': uses.add('action'); break
      case 'walk_run': uses.add('walk'); break
    }
  }
  return uses
}

function inspect(chosen: ReadonlySet<string>) {
  const cases = recipes.filter(r => !chosen.size || chosen.has(r.id))
  const failed: Recipe[] = []
  const checked: Array<{ recipe: Recipe; uses: ReadonlySet<Filter>; count: number }> = []
  const types = new Map<string, number>()
  const modes = new Map<PatchbayWakeMode, number>()
  let total = 0
  for (const recipe of cases) {
    const task = activity(recipe)
    const patch = task.ok ? task.built.patch : null
    const uses = patch && wiring(patch)
    if (!patch || !uses) {
      failed.push(recipe)
      continue
    }
    checked.push({ recipe, uses, count: patch.cables.length })
    total += patch.cables.length
    const type = patch.archetype ? kinds[patch.archetype] : '형식 미지정'
    types.set(type, (types.get(type) ?? 0) + 1)
    for (const { wake } of patch.cables) modes.set(wake, (modes.get(wake) ?? 0) + 1)
  }
  const counts = new Map(filters.map(key => [key, checked.filter(row => row.uses.has(key)).length]))
  return { checked, failed, counts, total, modes, types, cases }
}

function openLesson(recipe: Recipe, size?: number) {
  return html`<a key=${recipe.id} href=${'#' + patchbayCoursePath(recipe.id)} target="_blank" rel="noopener">
    ${recipe.id} · ${recipe.title}${size !== undefined && ` · 케이블 ${size}개`}${'\u00a0↗'}
  </a>`
}

function Summary({ chosen }: { readonly chosen: ReadonlySet<string> }) {
  const inventory = useMemo(() => inspect(chosen), [chosen])
  const { checked, failed, counts, total, modes, types, cases } = inventory
  const [filter, choose] = useState<Filter>('switch')
  const warning = failed.length > 0 && html`<p role="alert">
    배선을 읽지 못해 집계에서 제외한 업무 · ${failed.map(r => r.id).join(' · ')}
  </p>`
  if (!checked.length) return html`
    <div className="pc-stack pc-inventory" role="region" aria-label="기본 배선 집계">
      <strong>기본 배선을 확인할 수 없습니다.</strong>
      ${warning}
    </div>
  `
  const matches = checked.filter(row => row.uses.has(filter))
  const note = featureKeys.find(k => k === filter)
  const advice = note && guidance[note]
  const mentioned = advice ? cases.filter(r => r.parts.includes(advice[0])) : []
  return html`
    <div className="pc-stack pc-inventory" role="region" aria-label="기본 배선 집계">
      <strong data-jobs=${checked.length} data-cables=${total}>
        ${chosen.size ? '선택한' : '전체'} 업무 ${cases.length}개 중 ${checked.length}개 확인 · 케이블 ${total}개
      </strong>
      <p>패치 형식 · ${[...types].map(([name, count]) => `${name} ${count}개`).join(' · ')}<br />
        전달 시점 · ${WAKE_OPTIONS.filter(o => modes.has(o.mode)).map(o => `${o.label} ${modes.get(o.mode)}개`).join(' · ')}
      </p>
      <small>각 강좌를 처음 열 때의 배선입니다. 케이블 수에는 분기 입구도 포함합니다. 직접 고친 초안, 구현 가정, 운영 설정은 반영하지 않습니다.</small>
      ${warning}
      <label>기본 배선에서 찾을 기능
        <select aria-label="기본 배선에서 찾을 기능" value=${filter} onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
          const next = filters.find(key => key === event.currentTarget.value)
          if (next) choose(next)
        }}>
          <optgroup label="배선 기능">
            ${featureKeys.map(key => html`<option key=${key} value=${key}>${features[key]} · ${counts.get(key)}개 업무</option>`)}
          </optgroup>
          <optgroup label="전달 시점">
            ${WAKE_OPTIONS.map(o => html`<option key=${o.mode} value=${o.mode}>${o.label} · ${counts.get(o.mode)}개 업무</option>`)}
          </optgroup>
        </select>
      </label>
      <p aria-live="polite" data-matches=${matches.length}>
        ${matches.length ? `이 기능을 쓰는 업무 ${matches.length}개 · 새 탭에서 실습` : '확인한 기본 배선에 이 기능이 없습니다.'}
      </p>
      ${matches.length > 0 && html`<div className="pc-inventory-links" role="group" aria-label="배선에 쓰인 업무">
        ${matches.map(row => openLesson(row.recipe, row.count))}
      </div>`}
      ${advice && html`<div className="pc-stack">
        <p>${advice[1]}</p>
        ${mentioned.length > 0 && html`<details key=${filter}>
          <summary>업무 설계에 ${advice[0]} 포함 · ${mentioned.length}개</summary>
          <div className="pc-inventory-links">${mentioned.map(recipe => openLesson(recipe))}</div>
        </details>`}
      </div>`}
      ${(filter === 'CARRY' || filter === 'AT_TICK') && html`<p>
        강좌의 배선 실습에서 수신자를 고른 뒤 전달 설정의 전달 시점을 바꿔 보세요. 초안에서 설정을 확인할 수 있습니다.
      </p>`}
      ${filter === 'STEER' && html`<p>진행 중인 턴에 알리는 설정은 실제 랙에서 지원하는 연결에만 표시됩니다.</p>`}
    </div>
  `
}

export function WiringInventory({ chosen }: { readonly chosen: ReadonlySet<string> }) {
  const [expanded, set] = useState(false)
  const id = useId()
  return html`
    <div className="pc-wiring">
      <button type="button" className="pb-btn" aria-expanded=${expanded} aria-controls=${id}
        onClick=${() => set(!expanded)}>
        기본 배선에 쓰인 기능 ${expanded ? '접기 ↑' : '보기 ↓'}
      </button>
      <div id=${id} hidden=${!expanded}>${expanded && html`<${Summary} chosen=${chosen} />`}</div>
    </div>
  `
}
