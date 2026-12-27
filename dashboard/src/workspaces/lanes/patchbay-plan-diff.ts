import { html } from '../../lib/html'
import {
  describeCableFlow, humanFilterLabel, humanGateLabel, WAKE_OPTIONS, type PatchbayCable, type PatchbayPatch,
} from '../../patchbay/patchbay-model'

export function ConnectionChanges(props: {
  readonly patch: PatchbayPatch
  readonly groups: ReadonlyMap<string, string>
  readonly added: readonly PatchbayCable[]
  readonly removed: readonly PatchbayCable[]
}) {
  const utilities = new Map(props.patch.utilities.map((u) => [u.id, u]))
  const rows = (what: '추가' | '제거', changes: readonly PatchbayCable[]) => changes.map((cable) => {
    const wake = WAKE_OPTIONS.find((option) => option.mode === cable.wake)
    return html`
      <li key=${what + cable.id} data-change=${what === '추가' ? 'add' : 'remove'}>
        <span className="pb-plan-operation">${what}</span>
        <div>
          <strong>${describeCableFlow(cable, props.groups, utilities)}</strong>
          <div>${[wake?.label ?? cable.wake, humanFilterLabel(cable.whenFilter),
            cable.excludeActor ? '행위자 제외' : null,
            cable.gate !== null ? humanGateLabel(cable.gate, props.groups) : null,
            cable.review ? `검토 ${cable.review}` : null,
            cable.judge ? `심판 ${cable.judge}` : null].filter(Boolean).join(' · ')}</div>
          <code>${cable.fromJack} → ${cable.toJack}</code>
        </div>
      </li>
    `
  })
  return html`
    <ul className="pb-plan-diff" aria-label="연결 변경">
      ${rows('제거', props.removed)}
      ${rows('추가', props.added)}
    </ul>
    ${props.added.some((cable) => cable.gate !== null) && html`
      <p className="pb-plan-note" role="note">통과 조건은 신호가 올 때 확인합니다. 조건이 맞지 않으면 이 연결은 신호를 건너뜁니다.</p>
    `}
  `
}
