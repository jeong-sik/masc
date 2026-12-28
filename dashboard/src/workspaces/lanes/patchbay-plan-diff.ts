import type { PlanLine } from '../../api/patchbay-plan-wire'
import { html } from '../../lib/html'
import { splitInJack, splitOutJack, type JackParts } from '../../lib/patchbay-address'
import {
  describeCableFlow, humanFilterLabel, humanGateLabel, WAKE_OPTIONS, type PatchbayCable, type PatchbayPatch,
} from '../../patchbay/patchbay-model'

// Let a port move to the next line before breaking the name in two.
// A soft wrap adds no spaces or punctuation to the copied address.
function address(raw: string, split: (value: string) => JackParts | null) {
  const parts = split(raw)
  return parts === null ? raw : [raw.slice(0, -parts.port.length), html`<wbr key="port" />`, parts.port]
}

export function ConnectionChanges(props: {
  readonly before: PatchbayPatch
  readonly patch: PatchbayPatch
  readonly groups: ReadonlyMap<string, string>
  readonly added: readonly PatchbayCable[]
  readonly removed: readonly PatchbayCable[]
  readonly pick?: {
    readonly selected: ReadonlySet<string>
    readonly sources: ReadonlyMap<string, readonly PlanLine[]>
    readonly disabled: boolean
    readonly toggle: (id: string) => void
  }
}) {
  const byId = (doc: PatchbayPatch) => new Map(doc.utilities.map((u) => [u.id, u]))
  const current = byId(props.patch)
  const previous = props.before.utilities === props.patch.utilities ? current : byId(props.before)
  const rows = (operation: 'add' | 'remove', changes: readonly PatchbayCable[]) => changes.map((cable) => {
    const utilities = operation === 'add' ? current : previous
    const wake = WAKE_OPTIONS.find((option) => option.mode === cable.wake)
    const name = operation === 'add' ? '추가' : '제거'
    const flow = describeCableFlow(cable, props.groups, utilities)
    const pick = props.pick
    return html`
      <li key=${operation + cable.id} data-change=${operation} data-selected=${pick?.selected.has(cable.id)}>
        ${pick ? html`
          <label className="pb-plan-toggle">
            <input type="checkbox" aria-label=${name + ' · ' + flow} checked=${pick.selected.has(cable.id)}
              disabled=${pick.disabled} onChange=${() => pick.toggle(cable.id)} />
            <span className="pb-plan-operation">${name}</span>
          </label>
        ` : html`<span className="pb-plan-operation">${name}</span>`}
        <div>
          <strong>${flow}</strong>
          <div>${[wake?.label ?? cable.wake, humanFilterLabel(cable.whenFilter),
            cable.excludeActor ? '행위자 제외' : null,
            cable.gate !== null ? humanGateLabel(cable.gate, props.groups) : null,
            cable.review ? `검토 ${cable.review}` : null,
            cable.judge ? `심판 ${cable.judge}` : null].filter(Boolean).join(' · ')}</div>
        </div>
        <code><span>${address(cable.fromJack, splitOutJack)}</span> <span>→ ${address(cable.toJack, splitInJack)}</span></code>
        ${pick && html`
          <div className="pb-plan-cites">
            ${pick.sources.get(cable.id)?.map(line => html`
              <p key=${line.id}><b>요청 ${line.id}</b> ${line.text}</p>
            `)}
          </div>
        `}
      </li>
    `
  })
  return html`
    <ul className="pb-plan-diff" aria-label="연결 변경">
      ${rows('remove', props.removed)}
      ${rows('add', props.added)}
    </ul>
    ${props.added.some((cable) => cable.gate !== null) && html`
      <p className="pb-plan-note" role="note">통과 조건은 신호가 올 때 확인합니다. 조건이 맞지 않으면 이 연결은 신호를 건너뜁니다.</p>
    `}
  `
}
