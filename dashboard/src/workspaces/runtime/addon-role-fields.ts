import { useId, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { blockedReason, connectionLabel, modelChoices, runtimeModelIdentity, shortModelLabel, type ModelChoice, type ReviewRole } from './addon-role-plan'
import type { RoleSnapshot } from './addon-role-store'
import { sameSlots } from './addon-role-toml'

type Slots = readonly string[]
type Seats = readonly Slots[]
interface Props {
  readonly role: ReviewRole
  readonly search: string
  readonly reapproving: boolean
  readonly toggleApproval: () => void
  readonly pinned: boolean
  readonly togglePin: () => void
  readonly base: RoleSnapshot
  readonly seats: Seats
  readonly onChange: (value: Seats) => void
}

export function chooseGroup(group: ModelChoice, current: Slots) {
  const supported = new Set(group.alternatives.map(rt => rt.id))
  const keep = current.filter(id => supported.has(id))
  if (keep.length) return keep
  const first = group.alternatives.find(rt => rt.standing.state === 'verified')
    ?? group.alternatives.find(rt => rt.standing.state !== 'deferred')
    ?? group.runtime
  return [first.id]
}

export function seatLabel(base: RoleSnapshot, slots: Slots, enrolled?: string) {
  if (!slots.length) return '미배정'
  const names = slots.map(id => {
    const rt = base.catalog.find(r => r.id === id)
    if (enrolled && rt?.model !== enrolled) return enrolled
    return rt ? connectionLabel(rt) : '연결 확인 필요'
  })
  return [...new Set(names)].join(' → ')
}

function Voter({ role, base, seats, onChange, index, search }: Props & { readonly index: number }) {
  const title = role.title + (seats.length > 1 ? ' ' + (index + 1) : '')
  const output = role.seats[index]!
  const route = base.routes.get(output)
  const disabled = role.seats.slice(0, index + 1).some(key => base.routes.get(key)?.enabled === false)
  const reserve = route?.budget ?? base.routes.get(role.id)?.budget
  const groups = modelChoices(base.catalog, role, reserve)
  const slots = seats[index]!
  const current = groups.find(group => slots.length && slots.every(id => group.alternatives.some(rt => rt.id === id)))
  const taken = new Set(seats.flatMap((list, i) => {
    const head = i === index ? undefined : base.catalog.find(rt => list[0] === rt.id)
    return head ? [runtimeModelIdentity(head)] : []
  }))
  const select = (value: Slots) => onChange(seats.map((s, i) => i === index ? value : s))
  const pick = (event: ChangeEvent<HTMLSelectElement>) => {
    const group = groups.find(g => g.id === event.currentTarget.value)
    if (group) select(chooseGroup(group, slots))
  }
  const visible = slots.map(id => base.catalog.find(rt => rt.id === id))
  const candidates = current?.alternatives.filter(rt => !slots.includes(rt.id)) ?? []
  const selected = new Set(visible.map(rt => rt ? blockedReason(rt, role, reserve) : '등록되지 않은 연결'))
  const status = visible[0]?.standing.state
  const move = (i: number) => select([slots[i]!, ...slots.filter((_, j) => i !== j)])
  const choice = (g: ModelChoice) => html`
    <option key=${g.id} value=${g.id} disabled=${taken.has(runtimeModelIdentity(g.runtime))}>${g.label}</option>`
  const terms = search.trim().toLowerCase().split(/\s+/)
  const matches = groups.filter(g => {
    const text = (g.label + ' ' + g.runtime.model).toLowerCase()
    return terms.every(word => text.includes(word))
  })
  const options = groups.filter(g => matches.includes(g) || g === current)
  const agy = options.filter(g => g.runtime.review_model.is_antigravity)
  const rest = options.filter(g => !g.runtime.review_model.is_antigravity)
  return html`
    <div className="arp-seat">
      <label>
        ${seats.length > 1 && html`<span>검수자 ${index + 1}</span>`}
        <select aria-label=${title + ' 모델'} value=${current?.id ?? ''} disabled=${disabled} onChange=${pick}>
          ${!current && html`<option value="" disabled>${slots.length ? seatLabel(base, slots) + ' · 현재' : '모델 선택'}</option>`}
          ${agy.length > 0 && html`<optgroup label="AGY">${agy.map(choice)}</optgroup>`}
          ${rest.map(choice)}
        </select>
      </label>
      ${disabled && html`<small className="arp-warning">${route?.enabled === false
        ? '사용을 중지한 경로입니다.' : '앞 검수자의 경로가 꺼져 있습니다.'}</small>`}
      ${groups.length > 0 && !matches.length && html`<small>이 역할에 맞는 검색 결과가 없습니다.</small>`}
      ${!groups.length && html`<small>이 역할에 맞는 연결이 없습니다. 모델 화면에서 계정과 모델을 확인하세요.</small>`}
      ${[...selected].filter(Boolean).map(reason => html`<small key=${reason} className="arp-warning">${reason}</small>`)}
      ${status === 'deferred' && html`<small className="arp-warning">첫 연결이 대기 중입니다. 대체 연결을 확인해 주세요.</small>`}
      ${!disabled && slots.length > 0 && html`
        <details>
          <summary>${slots.length > 1 ? '연결 순서 · ' + slots.length + '개' : '연결과 대체 순서'}</summary>
          <p>첫 연결을 쓸 수 없으면 다음 순서로 넘어가요. 여러 번 시도해도 판정은 한 표입니다.</p>
          <ol>${slots.map((id, i) => html`
            <li key=${id}>
              <span>${visible[i]?.provider ?? '사용 불가'}<small>${id}</small></span>
              ${i > 0 && html`<button type="button" aria-label=${title + ' 연결 ' + (i + 1) + ' 먼저 사용'}
                onClick=${() => move(i)}>맨 앞</button>`}
              ${slots.length > 1 && html`<button type="button" aria-label=${title + ' 연결 ' + (i + 1) + ' 제외'}
                onClick=${() => select(slots.filter(key => key !== id))}>제외</button>`}
            </li>`)}</ol>
          ${candidates.length > 0 && html`<select aria-label=${title + ' 대체 연결 추가'} value=""
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => select([...slots, e.currentTarget.value])}>
            <option value="" disabled>같은 모델의 연결 추가</option>
            ${candidates.map(rt => html`<option key=${rt.id} value=${rt.id}>${rt.provider} · ${rt.id}</option>`)}
          </select>`}
        </details>`}
    </div>`
}

export function RoleFields(props: Props) {
  const { role, seats, base, onChange } = props
  const id = useId()
  const saved = base.panel.plan[role.id]
  const drift = saved?.some(vote => !sameSlots(vote.slots, base.routes.get(vote.output)?.slots ?? [])
    || vote.slots.some(key => base.catalog.find(rt => rt.id === key)?.model !== vote.model))
  const savedPin = saved?.[0]?.pinned === true
  const reassign = savedPin ? '현재 연결로 다시 고정' : '현재 경로로 팀 다시 배정'
  // The team can only take the connections that the server calls now.
  const adoptable = drift && saved?.length === seats.length && seats.length <= role.seats.length
    && seats.every((slots, i) => {
      const key = role.seats[i]!
      const route = base.routes.get(key)
      return !!route?.enabled && slots.length > 0 && sameSlots(slots, route.slots) && sameSlots(slots, base.admitted.get(key) ?? [])
    })
  const adoption = adoptable && html`
    <button type="button" className="btn-ghost" aria-pressed=${props.reapproving}
      aria-label=${role.title + ' ' + reassign} onClick=${props.toggleApproval}>
      ${props.reapproving ? (savedPin ? '고정 변경 취소' : '팀 재배정 취소') : reassign}
    </button>`
  const orderedAt = role.seats.findIndex(key => base.routes.get(key)?.order)
  const disabledAt = role.seats.findIndex((key, i) => i === orderedAt || base.routes.get(key)?.enabled === false)
  const enabledCount = disabledAt === -1 ? role.seats.length : disabledAt
  const resize = (size: number) => {
    if (size > enabledCount) return
    onChange(role.seats.slice(0, size).map((key, i) => seats[i] ?? base.routes.get(key)?.slots ?? []))
  }
  if (orderedAt >= 0 && orderedAt < seats.length) {
    const order = base.routes.get(role.seats[orderedAt]!)!.order
    return html`
      <section aria-labelledby=${id} className="arp-role">
        <h4 id=${id}>${role.title}<span className="ap-badge">읽기 전용</span></h4>
        <p>${role.task}</p>
        <p>${order === 'steps' ? '단계별 모델 순서(steps)' : '기본 모델 순서'}를 따릅니다.
          각 단계의 계정과 추론 설정은 모델 화면에서 바꾸세요.</p>
        ${role.seats.slice(0, seats.length).map((key, i) => {
          const calls = base.admitted.get(key) ?? []
          return html`<div key=${key} className="arp-seat">
            <b>${seats.length > 1 ? '검수자 ' + (i + 1) : '실행 경로'}</b>
            ${base.routes.get(key)?.enabled === false ? '사용 중지'
              : !calls.length ? '현재 실행할 수 있는 연결이 없습니다.'
                : html`<details><summary>${seatLabel(base, calls)}</summary><small>${calls.join(' → ')}</small></details>`}
          </div>`
        })}
        ${saved && html`<small>저장한 배정 · ${saved.map(v => seatLabel(base, v.slots, v.model)).join(' + ')}</small>`}
        ${seats.length > role.seats.length && html`<p className="arp-warning">
          기존 ${seats.length}개 모델 중 ${role.seats.length}개만 이 설치에서 허용됩니다. 플러그인 설치 설정을 확인해 주세요.</p>`}
        ${drift && html`<p className="arp-warning">저장한 배정과 현재 모델 경로가 다릅니다. 일치할 때까지 이 역할의 검수가 보류됩니다.</p>`}
        ${adoption}
      </section>`
  }
  if (seats.length > role.seats.length) {
    const limit = role.seats.length
    return html`
      <section aria-labelledby=${id} className="arp-role">
        <h4 id=${id}>${role.title}</h4>
        <p className="arp-warning">기존 ${seats.length}개 모델 중 ${limit}개만 이 설치에서 허용됩니다.
          ${limit ? '권한을 복원하거나 새 의뢰에 쓸 인원을 골라 주세요.' : '플러그인 설치 설정에서 이 역할을 다시 허용해 주세요.'}</p>
        <small>기존 팀 · ${base.panel.plan[role.id]?.map(v => seatLabel(base, v.slots, v.model)).join(' + ')}</small>
        ${enabledCount < limit && html`<small>꺼 둔 검수 경로는 설정 → 고급의 runtime.toml 원문에서 다시 켤 수 있습니다.</small>`}
        ${limit > 0 && html`<div className="arp-modes" role="group" aria-label=${role.title + ' 인원 조정'}>
          ${role.seats.map((key, i) => html`<button key=${key} type="button" disabled=${i >= enabledCount} onClick=${() => resize(i + 1)}>
            ${i ? (i + 1) + '개 합의로 변경' : '한 모델로 변경'}
          </button>`)}
        </div>`}
      </section>`
  }
  const multi = role.seats.length > 1
  const main = base.catalog.find(rt => rt.id === seats[0]?.[0])
  // The output reserve is the only per-seat eligibility difference. Start
  // with the most restrictive seats so an account alias never adds a vote.
  const reserve = (key: string) => base.routes.get(key)?.budget ?? base.routes.get(role.id)?.budget
  const capacity = role.seats.slice(0, enabledCount).map(key => new Set(base.catalog
    .filter(rt => !blockedReason(rt, role, reserve(key))).map(rt => runtimeModelIdentity(rt))).size)
  const possible = (size: number) => size <= enabledCount
    && capacity.slice(0, size).sort((a, b) => a - b).every((count, i) => count > i)
  const available = capacity.filter((_, i) => possible(i + 1)).length
  const quickReady = main && seats[0]?.every(slot => {
    const rt = base.catalog.find(item => item.id === slot)
    return !!rt && rt.model === main.model && !blockedReason(rt, role, reserve(role.id))
  })
  const familyOrder = new Map(base.reviewModelFamilies.map((f, i) => [f.model_identity, i]))
  const quick = (() => {
    const output = role.seats[1]
    if (!output || seats.length !== 1 || !main || !quickReady || !possible(2)) return []
    const mainIdentity = runtimeModelIdentity(main)
    const eligible = modelChoices(base.catalog, role, reserve(output))
      .filter(({ runtime }) =>
        runtime.review_model.is_antigravity
        && runtime.review_model.effective_effort === 'high'
        && runtimeModelIdentity(runtime) !== mainIdentity)
      .sort((a, b) => {
        const orderA = familyOrder.get(runtimeModelIdentity(a.runtime)) ?? Number.MAX_SAFE_INTEGER
        const orderB = familyOrder.get(runtimeModelIdentity(b.runtime)) ?? Number.MAX_SAFE_INTEGER
        return orderA !== orderB ? orderA - orderB : a.label.localeCompare(b.label, 'ko')
      })
    const picked: ModelChoice[] = []
    const seen = new Set<string>()
    for (const group of eligible) {
      const identity = runtimeModelIdentity(group.runtime)
      if (seen.has(identity)) continue
      seen.add(identity)
      picked.push(group)
      if (picked.length === 2) break
    }
    return picked
  })()
  const third = (() => {
    const output = role.seats[2]
    if (!output || quick.length < 2 || !possible(3)) return undefined
    const targetIdentity = runtimeModelIdentity(quick[1]!.runtime)
    return modelChoices(base.catalog, role, reserve(output)).find(({ runtime }) =>
      runtime.review_model.is_antigravity
      && runtime.review_model.effective_effort === 'high'
      && runtimeModelIdentity(runtime) === targetIdentity)
  })()
  const add = (options: readonly ModelChoice[]) => {
    onChange([seats[0]!, ...options.map((group, i) => chooseGroup(group, base.routes.get(role.seats[i + 1]!)?.slots ?? []))])
  }
  const keys = role.seats.slice(0, saved?.length ?? 1)
  const applied = keys.every(key => sameSlots(base.admitted.get(key) ?? [], base.routes.get(key)?.slots ?? []))
  return html`
    <section aria-labelledby=${id} className="arp-role">
      <div className="arp-line">
        <h4 id=${id}>${role.title}${role.images !== null && html`<span className="ap-badge">${role.images ? '그림' : '글'}</span>`}</h4>
        ${multi && html`<div className="arp-modes" role="group" aria-label=${role.title + ' 판정 방식'}>
          ${role.seats.map((key, index) => html`
            <button key=${key} type="button" aria-pressed=${seats.length === index + 1}
              disabled=${index >= enabledCount || (index > 0 && index + 1 > available && index + 1 > seats.length)}
              onClick=${() => resize(index + 1)}>${index ? (index + 1) + '개 합의' : '한 모델'}</button>`)}
        </div>`}
      </div>
      <p>${role.task}</p>
      ${disabledAt > 0 && (disabledAt === orderedAt
        ? html`<small>추가 검수자의 단계별 모델 순서는 모델 화면에서 바꾸세요.</small>`
        : html`<small>추가 검수 경로가 꺼져 있습니다. 설정 → 고급의 runtime.toml 원문에서 다시 켜면 인원을 늘릴 수 있습니다.</small>`)}
      ${multi && available > 0 && available < enabledCount && html`
        <small>현재 조건을 충족하는 서로 다른 모델은 최대 ${available}개입니다.</small>`}
      ${!applied && html`<p className="arp-warning">저장된 연결과 지금 부르는 연결이 다릅니다. 모델 화면에서 계정의 상태를 확인하세요.</p>`}
      ${drift && html`
        <p className="arp-warning">저장한 배정과 현재 모델 경로가 다릅니다. 일치할 때까지 이 역할의 검수가 보류됩니다.</p>
        ${(!savedPin || props.pinned) && adoption}
      `}
      ${seats.map((_, i) => html`<${Voter} key=${role.seats[i]} ...${props} index=${i} />`)}
      ${seats.length === 1 && base.panel.singleModelGuard && html`
        <div className="arp-quick">
          <button type="button" aria-label=${role.title + ' 단독 모델 고정'} aria-pressed=${props.pinned}
            disabled=${!enabledCount} onClick=${props.togglePin}>${props.pinned ? '✓ 단독 모델 고정' : '단독 모델 고정'}</button>
          <small>${props.pinned ? (main ? '선택한 모델과 연결을 기록해요. 배정과 다르면 검수를 보류합니다.' : '고정할 모델을 선택하세요.')
            : '고정하면 판정에 모델명도 남겨요. 같은 모델의 대체 연결만 쓸 수 있어요.'}</small>
        </div>`}
      ${quick.length > 0 && html`
        <div className="arp-quick" role="group" aria-label=${role.title + ' 교차 검수 추가'}>
          <span>교차 검수</span>
          ${quick.map(group => html`<button type="button" key=${group.id}
            onClick=${() => add([group])}>＋ ${shortModelLabel(group.runtime)}</button>`)}
          ${quick[0] && third && html`<button type="button" onClick=${() => add([quick[0]!, third])}>＋ 둘 다</button>`}
        </div>`}
      ${seats.length > 1 && html`<small className="arp-rule">같은 자료를 각자 검토해요. ${seats.length}개 모델 모두 통과해야 다음 단계로 넘어갑니다.</small>`}
    </section>`
}
