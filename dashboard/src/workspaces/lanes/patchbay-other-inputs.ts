import { useMemo } from 'react'
import { html } from '../../lib/html'
import {
  humanFilterLabel, humanGateLabel, shortJackLabel, wakeModeText,
  type PatchbayPatch, type PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import { patchbayPath } from '../../routes/paths'
import './patchbay-other-inputs.css'

export type OtherPatches =
  | { readonly kind: 'loading' | 'failed' }
  | { readonly kind: 'ready'; readonly snapshot: PatchbaySnapshot; readonly currentId: string }

/** Only the live, visible saved documents can answer this question. Match the
 * entire receiving jack: a group's broadcast and one-member assignment differ.
 * A utility id is local to a single patch, so the caller excludes those jacks. */
export function OtherInputs({ read, jack, groups }: {
  readonly read: OtherPatches
  readonly jack: string
  readonly groups: ReadonlyMap<string, string>
}) {
  const snapshot = read.kind === 'ready' ? read.snapshot : null
  const currentId = read.kind === 'ready' ? read.currentId : null
  const lines = useMemo(() => snapshot?.patches.flatMap(patch =>
    patch.enabled && patch.id !== currentId
      ? patch.cables.filter(cable => cable.toJack === jack).map(cable => ({ patch, cable }))
      : []) ?? [], [snapshot, currentId, jack])
  if (!snapshot) return html`<span className="pb-cable-hint" role="status">
    ${read.kind === 'failed' ? '다른 패치의 선 확인 불가 · 목록을 다시 읽으세요.' : '다른 패치의 선 확인 중…'}
  </span>`
  const partial = snapshot.refusedPatches.length > 0
  if (!lines.length && !partial) return null
  return html`
    <details className="pb-other-inputs" data-testid="pb-other-inputs">
      <summary>${lines.length ? `다른 선 ${lines.length}개${partial ? ' · 일부' : ''}` : '다른 선 확인 불완전'}</summary>
      <p>다른 켜진 패치에서 같은 잭으로 오는 선입니다. 실제 수신 여부는 각 선의 통과 기록에서 확인하세요.</p>
      ${partial && html`<p role="note">읽지 못한 패치는 포함하지 않았습니다.</p>`}
      ${!!lines.length && html`<ul>
        ${lines.map(({ patch, cable }) => html`
          <li key=${JSON.stringify([patch.id, cable.id])}>
            <a href=${'#' + patchbayPath(patch.id)} target="_blank" rel="noopener">
              ${patch.name || patch.id} <span>새 탭에서 열기 ↗</span>
            </a>
            <strong title=${cable.fromJack}>${shortJackLabel(cable.fromJack, groups, localModules(patch))} → ${wakeModeText(cable.wake)}</strong>
            <span>${[humanFilterLabel(cable.whenFilter), cable.gate && humanGateLabel(cable.gate, groups),
              cable.members && `받을 구성원 ${cable.members.join(', ')}`,
              cable.excludeActor && '작성자 제외'].filter(Boolean).join(' · ')}</span>
            <code>패치 ${patch.id} · 선 ${cable.id}</code>
          </li>
        `)}
      </ul>`}
    </details>
  `
}

function localModules(patch: PatchbayPatch) {
  return new Map(patch.utilities.map(utility => [utility.id, utility]))
}
