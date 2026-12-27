import { html } from '../../lib/html'
import {
  describeCableFlow, humanFilterLabel, humanGateLabel, WAKE_OPTIONS, type PatchbayCable, type PatchbayPatch,
} from '../../patchbay/patchbay-model'

export function ConnectionChanges(props: {
  readonly before: PatchbayPatch
  readonly patch: PatchbayPatch
  readonly groups: ReadonlyMap<string, string>
  readonly added: readonly PatchbayCable[]
  readonly removed: readonly PatchbayCable[]
}) {
  const byId = (doc: PatchbayPatch) => new Map(doc.utilities.map((u) => [u.id, u]))
  const current = byId(props.patch)
  const previous = props.before.utilities === props.patch.utilities ? current : byId(props.before)
  const rows = (operation: 'add' | 'remove', changes: readonly PatchbayCable[]) => changes.map((cable) => {
    const utilities = operation === 'add' ? current : previous
    const wake = WAKE_OPTIONS.find((option) => option.mode === cable.wake)
    return html`
      <li key=${operation + cable.id} data-change=${operation}>
        <span className="pb-plan-operation">${operation === 'add' ? '추가' : '제거'}</span>
        <div>
          <strong>${describeCableFlow(cable, props.groups, utilities)}</strong>
          <div>${[wake?.label ?? cable.wake, humanFilterLabel(cable.whenFilter),
            cable.excludeActor ? '행위자 제외' : null,
            cable.gate !== null ? humanGateLabel(cable.gate, props.groups) : null,
            cable.review ? `검토 ${cable.review}` : null,
            cable.judge ? `심판 ${cable.judge}` : null].filter(Boolean).join(' · ')}</div>
        </div>
        <code><span>${cable.fromJack}</span> <span>→ ${cable.toJack}</span></code>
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
