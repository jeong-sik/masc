import { useEffect, useId, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { runtimeTomlSourceGeneration } from '../../lib/runtime-toml-source-generation'
import { AddonPatchTargets } from './addon-patch-targets'
import type { RackModule } from './addon-rack'
import { chooseGroup, RoleFields, seatLabel } from './addon-role-fields'
import { assignment, distribution, modelChoices, runtimeModelIdentity, type Distribution } from './addon-role-plan'
import {
  currentAdmin, loadOutputLabels, loadRoles, previewRoles, RoleError, roleTarget, saveRoles,
  type RolePreview, type RoleSnapshot, type RoleTarget, type Session,
} from './addon-role-store'
import { sameSlots } from './addon-role-toml'
import { renderTomlKeySegment } from './lane-toml-editor'
import './addon-role-panel.css'

interface Props { readonly module: RackModule; readonly epoch: number; readonly expanded: boolean }

export function AddonRolePatch(props: Props) {
  const target = roleTarget(props.module)
  if (!currentAdmin(props.epoch)) return null
  if (!target) return html`<${AddonPatchTargets} module=${props.module} />`
  return html`<${RolePanel} key=${JSON.stringify([props.epoch, target.key])} ...${props} target=${target} />`
}

type Operation = 'read' | 'check' | 'save'
type Feedback = { kind: 'alert' | 'status'; text: string }

function RolePanel(props: Props & { readonly target: RoleTarget }) {
  const [target] = useState(props.target)
  const id = useId()
  const [open, setOpen] = useState(props.expanded)
  const [search, setSearch] = useState('')
  const [base, setBase] = useState<RoleSnapshot | null>(null)
  const [draft, setDraft] = useState<Distribution>(new Map())
  const [pinChanges, setPinChanges] = useState<ReadonlySet<string>>(new Set())
  const [reconcile, setReconcile] = useState<ReadonlySet<string>>(new Set())
  const [proof, setProof] = useState<RolePreview | null>(null)
  const [busy, setBusy] = useState<Operation | null>(null)
  const [feedback, setFeedback] = useState<Feedback | null>(null)
  const [uncertain, setUncertain] = useState(false)
  const request = useRef<AbortController | null>(null)
  const labelRequest = useRef<AbortController | null>(null)
  const [labels, setLabels] = useState<ReadonlyMap<string, string>>()
  const generation = runtimeTomlSourceGeneration.value
  const stale = !!base && base.generation !== generation && busy !== 'save'
  const locked = !!busy || stale || uncertain
  const view = base ? assignment(base.panel, base.routes, draft, base.catalog, reconcile, pinChanges) : null
  const adopt = (data: RoleSnapshot) => {
    setSearch('')
    setBase(data)
    setDraft(distribution(data.panel, data.routes))
    setReconcile(new Set())
    setPinChanges(new Set())
    setProof(null)
    setUncertain(false)
  }
  function update(value: Distribution) {
    if (request.current || locked) return
    setReconcile(new Set([...reconcile].filter(key => {
      const before = draft.get(key) ?? []
      const after = value.get(key) ?? []
      return before.length === after.length && before.every((s, i) => sameSlots(s, after[i]!))
    })))
    setPinChanges(new Set([...pinChanges].filter(id => value.get(id)?.length === 1)))
    setDraft(value)
    setProof(null)
    setFeedback(null)
  }
  function togglePin(id: string) {
    if (request.current || locked || proof) return
    const changes = new Set(pinChanges)
    if (!changes.delete(id)) changes.add(id)
    setPinChanges(changes)
    if (reconcile.has(id)) {
      const approvals = new Set(reconcile)
      approvals.delete(id)
      setReconcile(approvals)
    }
    setFeedback(null)
  }
  function toggleApproval(id: string) {
    if (request.current || locked || proof) return
    const keys = new Set(reconcile)
    if (!keys.delete(id)) keys.add(id)
    setReconcile(keys)
    setFeedback(null)
  }
  async function run(op: Operation) {
    if (request.current || !currentAdmin(props.epoch) || (op !== 'read' && locked)) return
    const controller = new AbortController()
    request.current = controller
    const session: Session = { signal: controller.signal, target, epoch: props.epoch }
    const live = () => !session.signal.aborted && currentAdmin(session.epoch)
    setBusy(op)
    setFeedback(null)
    try {
      if (op === 'read') {
        const loaded = await loadRoles(session)
        if (live()) adopt(loaded)
      } else if (op === 'check' && base && view?.changed && !view.problems.length) {
        const checked = await previewRoles(session, base, draft, reconcile, pinChanges)
        if (live()) setProof(checked)
      } else if (op === 'save' && base && proof) {
        const read = await saveRoles(session, base, proof)
        if (live()) {
          adopt(read)
          setFeedback({ kind: 'status', text: '배정을 저장하고 실행 설정을 확인했습니다. 의뢰는 시작하지 않았어요.' })
        }
      }
    } catch (error) {
      if (live()) {
        setProof(null)
        if (op === 'save') setUncertain(true)
        setFeedback({ kind: 'alert', text: error instanceof RoleError ? error.message
          : op === 'read' ? '모델 배정을 읽지 못했습니다. 플러그인과 런타임 연결을 확인해 주세요.'
            : '배정을 확인하지 못했습니다. 설정을 다시 읽어 주세요.' })
      }
    } finally {
      if (request.current === controller) {
        request.current = null
        if (live()) setBusy(null)
      }
    }
  }
  async function showLabels() {
    if (base || labels || request.current || labelRequest.current || !currentAdmin(props.epoch)) return
    const controller = new AbortController()
    labelRequest.current = controller
    try {
      const next = await loadOutputLabels({ signal: controller.signal, target, epoch: props.epoch })
      if (!controller.signal.aborted && currentAdmin(props.epoch)) setLabels(next)
    } catch {
      // Older workers still have usable, independently verified signal IDs.
    } finally {
      if (labelRequest.current === controller) labelRequest.current = null
    }
  }
  useLayoutEffect(() => () => {
    labelRequest.current?.abort()
    labelRequest.current = null
    request.current?.abort()
    request.current = null
  }, [])
  useEffect(() => {
    if (props.expanded) setOpen(true)
  }, [props.expanded])
  useEffect(() => {
    if (open && !base) void run('read')
  }, [open, base])
  const roles = base?.panel.roles ?? []
  const status = busy === 'read' ? '모델 확인 중…' : busy === 'check' ? '배정 검사 중…' : busy === 'save' ? '저장 후 확인 중…' : null

  return html`
    <section className="arp-panel" aria-label="역할별 모델">
      <button type="button" className="arp-open" aria-expanded=${open} aria-controls=${id}
        onClick=${() => setOpen(!open)}>
        <span>모델 배정</span>
        <small>${base ? roles.length + '개 역할' : '역할별 모델 선택'}${view?.changed ? ' · 변경 중' : ''}</small>
        <span aria-hidden="true">${open ? '−' : '+'}</span>
      </button>
      <div id=${id} className="arp-body" hidden=${!open}>
        ${base && view && html`
          <fieldset disabled=${locked || !!proof} hidden=${!!proof && !stale}>
            <input className="arp-filter" type="search" aria-label="모델 검색" placeholder="모델 이름이나 추론 강도로 검색"
              value=${search} onChange=${(event: ChangeEvent<HTMLInputElement>) => setSearch(event.currentTarget.value)} />
            ${base.panel.revision === null && html`<p>이 버전은 한 모델씩 배정합니다. 입력 형식을 알 수 없어 그림을 받는 HTTP 연결만 표시해요.</p>`}
            ${roles.some(r => r.limited) && html`<small className="arp-note">합의 인원을 늘리려면 플러그인 설치 설정에서 추가 검수자의 출력을 허용해 주세요.</small>`}
            ${roles.length > 1 && html`<${SharedChoice} base=${base} draft=${draft} update=${update} />`}
            ${roles.map(role => html`
              <${RoleFields} key=${role.id} role=${role} search=${search} base=${base} seats=${draft.get(role.id) ?? []}
                pinned=${view.pinnedRoles.has(role.id)} togglePin=${() => togglePin(role.id)}
                reapproving=${reconcile.has(role.id)} toggleApproval=${() => toggleApproval(role.id)}
                onChange=${(seats: readonly (readonly string[])[]) => update(new Map(draft).set(role.id, seats))} />`)}
            ${base.catalog.some(rt => rt.exact_slot_kind === 'cli') && roles.some(r => r.images) && html`
              <small className="arp-note">그림 검수에는 그림을 받는 모델만 표시해요. CLI는 질문과 그림을 한 메시지로 보내는 역할에서 쓸 수 있어요.</small>`}
            ${base.catalog.some(rt => rt.needsAccountLimit) && html`
              <details className="arp-shared"><summary>동시 실행 한도가 필요한 CLI 연결</summary>
                <p>런타임 설정에서 다음 계정의 동시 실행 한도(max-concurrent)를 먼저 정해 주세요.</p>
                ${Array.from(new Set(base.catalog.filter(rt => rt.needsAccountLimit).map(rt => rt.provider_id)),
                  id => html`<small key=${id}>[providers.${renderTomlKeySegment(id)}]</small>`)}
              </details>`}
          </fieldset>
          ${view.problems.map(text => html`<p className="arp-warning" key=${text}>${text}</p>`)}
          ${proof && !stale && html`<${ReviewChanges} base=${base} draft=${draft} proof=${proof} />`}
        `}
        ${stale && !uncertain && html`<p role="alert">다른 설정이 저장됐어요. 다시 읽고 배정을 확인해 주세요.</p>`}
        ${feedback && html`<p role=${feedback.kind}>${feedback.text}</p>`}
        <div className="arp-line arp-footer">
          ${status ? html`<span role="status">${status}</span>` : html`
            ${!base || stale || uncertain || !view?.changed
              ? html`<button type="button" className="btn-ghost" onClick=${() => void run('read')}>다시 읽기</button>`
              : proof
                ? html`<button type="button" className="btn-ghost" onClick=${() => setProof(null)}>더 수정하기</button>`
                : html`<button type="button" className="btn-ghost" onClick=${() => { adopt(base); setFeedback(null) }}>변경 취소</button>`}
            ${base && !locked && view?.changed && html`
              <button type="button" className="btn-primary" disabled=${!!view.problems.length}
                onClick=${() => void run(proof ? 'save' : 'check')}>${proof ? '배정 저장' : '변경 내용 확인'}</button>`}
          `}
        </div>
      </div>
    </section>
    <${AddonPatchTargets} module=${props.module} outputLabels=${base?.panel.outputs ?? labels} onOpen=${() => void showLabels()} />`
}

interface DraftProps { readonly base: RoleSnapshot; readonly draft: Distribution }
function SharedChoice({ base, draft, update }: DraftProps & { update: (next: Distribution) => void }) {
  const choices = base.panel.roles.map(role => {
    const seats = draft.get(role.id) ?? []
    if (seats.length > role.seats.length
      || role.seats.slice(0, seats.length).some(key => base.routes.get(key)?.enabled === false || base.routes.get(key)?.order)) return []
    const peers = new Set(seats.slice(1).flatMap(slots => {
      const rt = base.catalog.find(candidate => candidate.id === slots[0])
      return rt ? [runtimeModelIdentity(rt)] : []
    }))
    return modelChoices(base.catalog, role, base.routes.get(role.id)?.budget)
      .filter(g => !peers.has(runtimeModelIdentity(g.runtime)))
  })
  const common = (choices[0] ?? []).filter(g => choices.every(list => list.some(c => c.id === g.id)))
  if (!common.length) return null
  const choose = (event: ChangeEvent<HTMLSelectElement>) => {
    const selected = common.find(g => g.id === event.currentTarget.value)
    if (selected) update(new Map(base.panel.roles.map((role, i) => {
      const [current = [], ...others] = draft.get(role.id) ?? []
      return [role.id, [chooseGroup(choices[i]!.find(g => g.id === selected.id)!, current), ...others]]
    })))
  }
  return html`<details className="arp-shared">
    <summary>첫 모델을 모든 역할에 한 번에 배정</summary>
    <select value="" aria-label="모든 역할의 첫 모델" onChange=${choose}>
      <option value="" disabled>공통으로 쓸 수 있는 모델</option>
      ${common.map(group => html`<option key=${group.id} value=${group.id}>${group.label}</option>`)}
    </select>
  </details>`
}

function ReviewChanges({ base, draft, proof }: DraftProps & { readonly proof: RolePreview }) {
  const previous = distribution(base.panel, base.routes)
  const heading = useRef<HTMLHeadingElement>(null)
  useEffect(() => { heading.current?.focus() }, [])
  const limits = new Map<string, { count: number; labels: string[] }>()
  for (const item of proof.limits) {
    const current = limits.get(item.provider) ?? { count: item.limit, labels: [] }
    current.labels.push(seatLabel(base, [item.id]))
    limits.set(item.provider, current)
  }
  return html`
    <section className="arp-confirm" aria-label="배정 변경 확인">
      <h4 ref=${heading} tabIndex=${-1}>저장할 배정</h4>
      ${base.panel.roles.map(role => {
        const from = previous.get(role.id) ?? []
        const to = draft.get(role.id) ?? []
        if (!proof.active.some(row => row.primary === role.id)) return null
        const saved = base.panel.plan[role.id]?.map(member => seatLabel(base, member.slots, member.model)) ?? from.map(s => seatLabel(base, s))
        return html`<div key=${role.id}>
          <strong>${role.title} · ${to.length === 1 ? '한 모델' : to.length + '개 전원 합의'}</strong>
          ${to.length === 1 && base.panel.singleModelGuard && html`<small>${proof.plan[role.id]?.[0]?.pinned
            ? '새 의뢰에 이 모델과 연결 순서를 고정하고 판정에 모델명을 남겨요.'
            : base.panel.plan[role.id]?.[0]?.pinned
              ? '새 의뢰부터 단독 모델 고정을 해제해요. 판정할 때 설정된 연결을 사용해요.'
              : '모델 고정 안 함 · 판정할 때 설정된 연결을 사용해요.'}</small>`}
          ${base.panel.plan[role.id] ? html`<details>
            <summary>${base.panel.plan[role.id]?.[0]?.pinned ? '기존 고정 모델' : '기존 팀'} · ${saved.join(' + ')}</summary>
            ${base.panel.plan[role.id]!.map(vote => html`<small key=${vote.output}>${vote.model} · ${vote.slots.join(' → ')}</small>`)}
          </details>` : html`<small>기존 · ${saved.join(' + ')}</small>`}
          ${to.map((s, i) => html`<details key=${i}><summary>${seatLabel(base, s)}</summary><small>${s.join(' → ')}</small></details>`)}
        </div>`
      })}
      ${Array.from(limits, ([provider, item]) => html`<p key=${provider} className="arp-warning">
        ${item.labels.join(', ')}에 이 계정의 동시 실행 한도 ${item.count}건을 설정합니다. 같은 계정의 검수가 이 한도를 공유해요.
      </p>`)}
      <p>저장만으로 의뢰가 시작되지는 않습니다. CLI도 검수 자료를 외부로 보낼 수 있고 모델마다 사용료가 발생할 수 있어요.</p>
      ${proof.changePanel && proof.active.some(({ primary }) =>
        (previous.get(primary)?.length ?? 0) > 1 || (draft.get(primary)?.length ?? 0) > 1) &&
        html`<p>팀 구성은 새 의뢰부터 적용됩니다.</p>`}
      ${proof.edits.length > 0 && html`<p>기존 의뢰에서 ${base.panel.singleModelGuard ? '고정하지 않은 단독 검수' : '단독 검수'}는 다음 판정부터 바뀐 연결을 쓸 수 있어요.</p>`}
      ${base.panel.revision !== null && html`<p>기존 의뢰의 ${base.panel.singleModelGuard ? '고정 모델과 검수 팀' : '검수 팀'}은 처음 배정한 모델과 연결 순서를 유지해요. 실행 설정이 이와 다르면 검수를 보류해요.</p>`}
    </section>`
}
