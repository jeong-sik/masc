import { useEffect, useId, useLayoutEffect, useRef, useState, type ChangeEvent } from 'react'
import { authSession, canManageWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { unsavedPatch } from '../lanes/patchbay-drafts'
import {
  cableSignature, parseInJack, wakeOptionsFor, type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../lanes/patchbay-model'
import { defaultPatchbayTransport } from '../lanes/patchbay-relay'
import type { RackModule } from './addon-rack'
import {
  blank, deliveryRule, destinations, installedSource, isDispatch, outputsFor, related, retarget, saveTargets, targetProblem,
  type InstalledSource, type SaveNotice, type TargetTransport,
} from './addon-patch-target-model'
import './addon-patch-targets.css'

interface Props {
  readonly module: RackModule
  readonly outputLabels?: ReadonlyMap<string, string>
  readonly onOpen?: () => void
  readonly transport?: TargetTransport
}

export function AddonPatchTargets(props: Props) {
  const source = installedSource(props.module)
  const epoch = sessionEpoch.value
  if (!source || !canManageWorkspaceContent(authSession.value)) return null
  return html`<${ConnectionPanel} key=${JSON.stringify([epoch, source.key])}
    ...${props} source=${source} epoch=${epoch} />`
}

interface PanelProps extends Props {
  readonly source: InstalledSource
  readonly epoch: number
}

/** An empty installation opens with no selection. Only choosing or editing
 * a new patch makes the blank draft the reader's selection. Across a read
 * we carry the ID alone, never the previous contents or authority. */
type PatchSelection<T = { readonly patchId: string }> = 'initial' | 'new' | T

function ConnectionPanel(props: PanelProps) {
  const id = useId()
  const [open, setOpen] = useState<boolean | null>(null)
  const [read, setRead] = useState<{ version: number; selection: PatchSelection }>({ version: 0, selection: 'initial' })
  const reload = (selection: PatchSelection) => setRead(prev => ({ version: prev.version + 1, selection }))
  return html`
    <section className="apt-panel" aria-label="다음 담당자">
      <button type="button" className="apt-open" aria-expanded=${open === true} aria-controls=${id}
        onClick=${() => { if (!open) props.onOpen?.(); setOpen(!open) }}>
        <span>담당자 연결</span><small>개인 · 팀</small><span aria-hidden="true">${open ? '−' : '+'}</span>
      </button>
      <div id=${id} hidden=${!open}>
        ${open !== null && html`<${RoutingEditor} ...${props} key=${read.version} selection=${read.selection} reload=${reload} />`}
      </div>
    </section>
  `
}

interface Editor {
  readonly snapshot: PatchbaySnapshot
  readonly selected: PatchSelection<PatchbayPatch>
  readonly draft: PatchbayPatch
}

type Notice =
  | SaveNotice
  | { kind: 'saved'; message: string }
  | { kind: 'missing'; message: string; savedId: string | null }

const patchLink = (id?: string) => html`<a href=${'#' + patchbayPath(id)}>Patchbay 열기 ↗</a>`

function RoutingEditor({
  module, source, transport = defaultPatchbayTransport, outputLabels, epoch, selection, reload,
}: PanelProps & { readonly selection: PatchSelection; readonly reload: (selection: PatchSelection) => void }) {
  const readOnlyNote = useId()
  const [editor, setEditor] = useState<Editor | null>(null)
  const [addFrom, setAddFrom] = useState('')
  const [saving, setSaving] = useState(false)
  const [notice, setNotice] = useState<Notice | null>(null)
  const savingNow = useRef(false)
  const controller = useRef<AbortController | null>(null)

  function select(snapshot: PatchbaySnapshot, selected: Editor['selected']) {
    setNotice(null)
    setAddFrom('')
    setEditor({ snapshot, selected, draft: typeof selected === 'string' ? blank(snapshot, source, module.title) : selected })
  }

  // A change of workspace or worker remounts the editor. Abort its reads
  // before a pending validation can dispatch a mutation from the old screen.
  useLayoutEffect(() => {
    const request = new AbortController()
    controller.current = request
    return () => request.abort()
  }, [])
  useEffect(() => {
    const signal = controller.current?.signal
    if (!signal) return
    function refused() {
      if (!signal?.aborted && isEpochCurrent(epoch)) setNotice({ kind: 'reload', message: 'Patchbay 연결을 읽지 못했습니다.' })
    }
    void transport.loadSnapshot(signal).then(result => {
      if (signal.aborted || !isEpochCurrent(epoch)) return
      if (!result.ok) return refused()
      if (selection === 'new') return select(result.value, 'new')
      const choices = related(result.value, source, outputsFor(source, result.value))
      if (selection === 'initial') return select(result.value, choices.find(p => p.enabled) ?? choices[0] ?? 'initial')
      const selected = choices.find(p => p.id === selection.patchId)
      if (selected) return select(result.value, selected)
      const saved = result.value.patches.find(p => p.id === selection.patchId)
      setEditor(null)
      setNotice({
        kind: 'missing',
        savedId: saved?.id ?? null,
        message: saved
          ? `‘${saved.id}’ 패치는 저장되어 있지만 이 설치의 연결 목록에는 없습니다. Patchbay에서 연결을 확인하세요.`
          : `패치 목록에서 ‘${selection.patchId}’ 패치를 찾지 못했습니다. 목록을 열어 다시 선택해 주세요.`,
      })
    }, refused)
  }, [transport, epoch, selection])

  const feedback = notice && html`<p className=${notice.kind === 'saved' ? 'apt-ok' : 'apt-error'}
    role=${notice.kind === 'saved' ? 'status' : 'alert'}>${notice.message}</p>`
  const needsReload = notice?.kind === 'reload' || notice?.kind === 'read_back'
  function readAgain() {
    if (!editor) return reload(selection)
    if (notice?.kind === 'read_back') return reload({ patchId: editor.draft.id })
    if (typeof editor.selected === 'string') return reload(editor.selected)
    reload({ patchId: editor.selected.id })
  }
  const retry = notice?.kind === 'missing'
    ? html`<div className="apt-footer">
        ${notice.savedId && patchLink(notice.savedId)}
        <button type="button" className="btn-ghost" onClick=${() => reload('initial')}>목록 열기</button>
      </div>`
    : html`<button type="button" className="btn-ghost" onClick=${readAgain}>다시 불러오기</button>`
  if (!editor) return html`<div className="apt-body">${notice ? html`${feedback} ${retry}`
    : html`<p role="status">연결을 불러오는 중…</p>`}</div>`

  const { snapshot, selected, draft } = editor
  const base = typeof selected === 'string' ? null : selected
  const outputs = outputsFor(source, snapshot)
  // Removing the last route can take the patch we just saved out of
  // related(). The picker still names that receipt until we leave it.
  const choices = related(snapshot, source, outputs)
  const patches = base && !choices.some(p => p.id === base.id) ? [base, ...choices] : choices
  const nameCounts = new Map<string, number>()
  for (const p of patches) nameCounts.set(p.name, (nameCounts.get(p.name) ?? 0) + 1)
  const patchLabel = (p: PatchbayPatch) => nameCounts.get(p.name) === 1 ? p.name || p.id : `${p.name} (${p.id})`
  const people = destinations(snapshot, draft)
  const limited = !draft.operatorAuthority
    && people.filter(p => p.kind === 'personal').length < (snapshot.configuredKeeperNames?.length ?? 0)
  const link = patchLink(base?.id)
  if (!outputs.size) return html`<div className="apt-body"><p>현재 연결할 수 있는 신호가 없습니다.</p>${link}${retry}</div>`
  const label = (id: string) => outputLabels?.get(id) ?? id
  const managed = draft.cables.filter(c => outputs.has(c.fromJack) && isDispatch(c.toJack))
  const hasOther = draft.cables.some(c => outputs.has(c.fromJack) && !isDispatch(c.toJack))
  const edited = (c: PatchbayCable) => !base?.cables.some(b => cableSignature(c) === cableSignature(b))
  const changed = managed.filter(edited)
  const removed = base?.cables.filter(b => !draft.cables.some(c => c.id === b.id)).length ?? 0
  const dirty = changed.length > 0 || removed > 0
  const held = unsavedPatch()?.patch.id === draft.id
  const locked = saving || needsReload
  // Keep the picker available so readers can inspect this route and switch
  // to a patch they can edit. Only new patches have no stored decision.
  const readOnly = base !== null && !base.access?.editable
  const routesLocked = locked || held || readOnly
  const repeated = new Set(managed.map(c => c.fromJack)).size < managed.length
  const policy = deliveryRule(base, addFrom)

  function update(next: PatchbayPatch) {
    if (savingNow.current || routesLocked) return
    setNotice(null)
    setEditor({ snapshot, selected: base ?? 'new', draft: next })
  }

  async function save() {
    const signal = controller.current?.signal
    if (!signal || savingNow.current || !dirty || routesLocked) return
    const active = () => !signal.aborted && isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek())
    savingNow.current = true
    setSaving(true)
    const result = await saveTargets(transport, source, snapshot, base, draft, signal, active)
    savingNow.current = false
    if (!active()) return
    setSaving(false)
    if (result.kind === 'saved') {
      select(result.snapshot, result.patch)
      setNotice({ kind: 'saved', message: draft.enabled
        ? 'Patch 연결을 저장했습니다. 워커의 담당자 승인과 알림 권한은 별도로 확인해 주세요.'
        : '연결을 저장했습니다. Patch는 꺼져 있습니다. 워커 설정을 확인한 뒤 Patchbay에서 켜세요.' })
    } else if (result.kind !== 'cancelled') setNotice(result)
  }

  function targetSelect(from: string, name: string, old?: PatchbayCable) {
    const oldTarget = old && parseInJack(old.toJack)?.target
    const missing = old && !people.some(p => p.jack === old.toJack)
    const choose = (event: ChangeEvent<HTMLSelectElement>) => {
      if (routesLocked) return
      const to = event.currentTarget.value
      if (!outputs.has(from) || !people.some(p => p.jack === to && p.members?.length !== 0)) return
      const next = retarget(draft, base, from, to, old)
      if (!next) return
      const cable = old ? next.cables.find(c => c.id === old.id) : next.cables.at(-1)
      if (!cable) return
      const problem = targetProblem(next, cable, snapshot)
      if (problem) {
        setNotice({ kind: 'refused', message: problem })
        return
      }
      update(next)
      if (!old) setAddFrom('')
    }
    return html`
      <select aria-label=${name} value=${old?.toJack ?? ''} disabled=${!from} onChange=${choose}>
        ${!old && html`<option value="" disabled>받는 곳 선택</option>`}
        ${missing && html`<option value=${old.toJack} disabled>
          ${oldTarget?.kind === 'keeper' ? oldTarget.name : oldTarget?.kind === 'group' ? oldTarget.id : ''} · 설정 확인 필요
        </option>`}
        ${(['personal', 'team'] as const).map(kind => html`
          <optgroup key=${kind} label=${kind === 'personal' ? '개인 Keeper' : '팀에서 한 명'}>
            ${people.filter(p => p.kind === kind).map(p => {
              const already = managed.some(c => c !== old && c.fromJack === from && c.toJack === p.jack)
              const steer = (old?.wake ?? (policy.kind === 'copy' ? policy.rule.wake : null)) === 'STEER' && kind === 'team'
              return html`<option key=${p.jack} value=${p.jack} disabled=${already || steer || p.members?.length === 0}>
                ${p.members ? '팀 · ' + p.label + ' (' + p.members.length + '명)' : '개인 · ' + p.label}
                ${already && p.jack !== old?.toJack ? ' · 연결됨' : ''}
              </option>`
            })}
          </optgroup>
        `)}
      </select>
    `
  }

  return html`
    <div className="apt-body">
      <p>신호를 개인에게 보내거나 팀에서 한 명을 배정합니다. 담당자를 바꿔도 도구 권한은 그대로입니다.</p>
      <div className="apt-bar">
        ${patches.length > 0 ? html`<select aria-label="편집할 Patch" value=${base?.id ?? ''} disabled=${dirty || locked}
          aria-describedby=${readOnly ? readOnlyNote : undefined}
          onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
            const id = e.currentTarget.value
            const choice = id === '' ? 'new' : patches.find(p => p.id === id)
            if (choice) select(snapshot, choice)
          }}>
          ${patches.map(p => html`
            <option key=${p.id} value=${p.id}>${p.access?.editable ? '' : '읽기 전용 · '}${patchLabel(p)} · ${p.enabled ? '켜짐' : '꺼짐'}</option>
          `)}
          <option value="">새 Patch 만들기</option>
        </select>` : html`<strong>새 Patch · ${draft.name}</strong>`}
        ${link}
      </div>
      ${readOnly && html`
        <p id=${readOnlyNote} role="note">
          이 패치의 연결은 볼 수만 있습니다. 담당자를 바꾸려면 편집할 수 있는 패치를 고르거나 새로 만드세요.
        </p>
      `}
      ${!readOnly && held && html`<p role="alert" className="apt-error">Patchbay에 저장 전인 편집이 있습니다. 그곳에서 먼저 마무리해 주세요.</p>`}
      <fieldset disabled=${routesLocked} className="apt-routes">
        ${managed.map(c => {
          const id = outputs.get(c.fromJack)!
          const name = label(id)
          return html`<div key=${c.id} className="apt-line" data-edited=${edited(c)}>
            <div title=${id}><b>${name}</b>
              <small>${wakeOptionsFor(c).find(w => w.mode === c.wake)?.label}
                ${c.gate || c.whenFilter !== 'any' ? ' · 조건 유지' : ''}</small>
            </div>
            ${targetSelect(c.fromJack, name + ' 담당자', c)}
            <button type="button" className="btn-ghost" aria-label=${name + ' 연결 해제'}
              onClick=${() => update({ ...draft, cables: draft.cables.filter(x => x.id !== c.id) })}>해제</button>
          </div>`
        })}
        ${!managed.length && html`<p>아래에서 신호와 받을 곳을 고르세요.</p>`}
        <div className="apt-line apt-add">
          <select aria-label="추가할 신호" value=${addFrom}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => setAddFrom(e.currentTarget.value)}>
            <option value="" disabled>＋ 신호 선택</option>
            ${Array.from(outputs, ([jack, id]) => html`<option key=${jack} value=${jack}>${label(id)}</option>`)}
          </select>
          ${policy.kind === 'complex' ? html`<small>전달 조건을 고르려면 Patchbay에서 연결하세요.</small>`
            : targetSelect(addFrom, '추가할 담당자')}
        </div>
        ${policy.kind === 'copy' && html`<small>기존 전달 조건과 시점을 그대로 사용합니다.</small>`}
        ${!base && html`<label className="apt-enable"><input type="checkbox" checked=${draft.enabled}
          onChange=${(e: ChangeEvent<HTMLInputElement>) => update({ ...draft, enabled: e.currentTarget.checked })} />저장할 때 새 Patch 켜기</label>`}
      </fieldset>
      ${(managed.some(c => c.wake === 'STEER') || policy.kind === 'copy' && policy.rule.wake === 'STEER')
        && html`<p>진행 중인 턴에 알리는 신호는 개인만 받을 수 있습니다.</p>`}
      ${hasOther && html`<p>다른 형식의 연결은 Patchbay에서 편집합니다.</p>`}
      ${limited
        ? html`<p>여기서는 운영 Keeper로 확인된 담당자만 고를 수 있습니다. 팀의 인원도 같은 기준으로 셉니다.</p>`
        : !people.some(p => p.members?.length !== 0) && html`<p>먼저 Keeper를 등록하거나 팀에 구성원을 추가하세요.</p>`}
      ${repeated && html`<p>한 신호에 여러 곳을 연결했습니다. 같은 담당자가 개인과 팀을 겸할 수 있습니다.</p>`}
      ${dirty && html`<p>변경 ${changed.length}건 · 해제 ${removed}건. ${draft.enabled
        ? '다음 신호에서 모델 비용이 발생할 수 있습니다.' : 'Patch가 꺼져 있어 전달을 시작하지 않습니다.'}
        <small>워커 설정을 확인하세요. 제작과 검수를 다른 담당자가 맡아야 하거나 알림 전담자가 정해져 있을 수 있습니다.</small></p>`}
      ${feedback}
      <div className="apt-footer">
        ${needsReload ? retry : html`
          ${dirty ? html`<button type="button" className="btn-ghost" disabled=${saving}
            onClick=${() => select(snapshot, selected)}>되돌리기</button>` : retry}
          <button type="button" className="btn-primary" disabled=${!dirty || routesLocked} onClick=${save}>
            ${saving ? '확인 중…' : '연결 저장'}
          </button>
        `}
      </div>
    </div>
  `
}
