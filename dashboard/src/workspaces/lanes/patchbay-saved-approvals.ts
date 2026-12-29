import { useId, useImperativeHandle, useRef, useState, type Ref, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import type { PatchbayPatch, PatchbaySnapshot } from '../../patchbay/patchbay-model'

type SavedPatch = Pick<PatchbayPatch, 'id' | 'name' | 'enabled' | 'outsideText'>
type Policy = NonNullable<PatchbaySnapshot['outsideTextPolicy']>

export interface SavedRules {
  readonly patches: readonly SavedPatch[]
  readonly hasRefusals: boolean
  readonly read: 'loading' | 'failed' | 'loaded'
}

// Index only the selections in the server's saved documents. The Keeper
// decides who wrote the text, which effects a particular call has, whether
// records are available and who must answer. This view never predicts that.
export function savedApprovalChoices(saved: SavedRules, policy: Policy, keeper: string, writer: string) {
  if (saved.read !== 'loaded' || !policy.readable) return null
  if (!keeper || !policy.writers.includes(writer)) return null
  const sources = new Map<string, Set<SavedPatch>>()
  for (const patch of saved.patches) {
    if (!patch.enabled) continue
    for (const rule of patch.outsideText ?? []) {
      if (rule.keeper !== keeper || !rule.writers.includes(writer)) continue
      for (const effect of rule.ask) {
        const matches = sources.get(effect) ?? new Set<SavedPatch>()
        matches.add(patch)
        sources.set(effect, matches)
      }
    }
  }
  // The server can read approval rows from a file whose cables it refused.
  // Such a file may be absent from the rack's patch list.
  const complete = !saved.hasRefusals && policy.problems.length === 0
  return {
    selected: [...sources].map(([effect, patches]) => ({ effect, patches: [...patches].map(p => ({ id: p.id, name: p.name })) })),
    unselected: complete ? policy.effects.filter(effect => !sources.has(effect)) : null,
  }
}

export type InspectSavedScope = (keeper: string, writer: string) => void

interface Props {
  readonly saved: SavedRules
  readonly policy: Policy
  readonly keepers: readonly string[]
  readonly inspectRef?: Ref<InspectSavedScope>
  readonly editor?: {
    readonly rules: PatchbayPatch['outsideText']
    readonly start: (keeper: string, writer: string) => void
  }
}

export function SavedApprovalScope({ saved, policy, keepers, inspectRef, editor }: Props) {
  const id = useId()
  const button = useRef<HTMLButtonElement>(null)
  const [open, setOpen] = useState(false)
  const [keeper, setKeeper] = useState('')
  const [writer, setWriter] = useState('')
  useImperativeHandle(inspectRef, (): InspectSavedScope => (name, author) => {
    setKeeper(name)
    setWriter(author)
    setOpen(true)
    button.current?.focus()
  }, [])
  const who = keepers.includes(keeper) ? keeper : ''
  const source = policy.writers.includes(writer) ? writer : ''
  const choices = open ? savedApprovalChoices(saved, policy, who, source) : null
  return html`
    <button type="button" ref=${button} aria-expanded=${open} aria-controls=${open ? id : undefined}
      onClick=${() => setOpen(value => !value)}>저장된 승인 범위 보기</button>
    ${open && html`
      <div id=${id} className="pb-approval-row" role="group" aria-label="저장된 승인 범위">
        <p>저장된 패치 중 켜진 패치만 봅니다. 편집 중인 내용은 저장 후 반영됩니다.</p>
        ${saved.read === 'loading' ? html`<p role="status">규칙을 읽고 있습니다.</p>`
          : saved.read === 'failed' || !policy.readable
            ? html`<p role="alert">규칙을 확인할 수 없어 범위를 표시하지 않습니다.</p>`
            : html`
              <div className="pb-approval-options">
                <label>Keeper
                  <select value=${who} aria-label="승인 범위를 볼 Keeper"
                    onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setKeeper(e.currentTarget.value)}>
                    <option value="">Keeper 선택</option>
                    ${keepers.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
                  </select>
                </label>
                <label>글의 출처
                  <select value=${source} aria-label="승인 범위를 볼 글의 출처"
                    onChange=${(e: SyntheticEvent<HTMLSelectElement>) => setWriter(e.currentTarget.value)}>
                    <option value="">출처 선택</option>
                    ${policy.writers.map(name => html`<option key=${name} value=${name}>${approvalRuleLabel(name)}</option>`)}
                  </select>
                </label>
              </div>
              ${choices && html`
                <div aria-live="polite">
                  ${choices.unselected !== null && choices.selected.length === 0 && html`
                    <p>켜진 패치에 ${who}의 ‘${approvalRuleLabel(source)}’ 출처로 승인을 요청할 작업이 없습니다.</p>
                    ${editor && choices.unselected.length > 0 && (
                      editor.rules?.some(rule => rule.keeper === who && rule.writers.includes(source))
                        ? html`<p>이 패치의 편집 내용에 같은 출처가 있습니다. 저장과 활성화 상태를 확인하세요.</p>`
                        : html`<button type="button" onClick=${() => editor.start(who, source)}>
                            이 패치에 ‘${approvalRuleLabel(source)}’ 규칙 작성
                          </button>`
                    )}
                  `}
                  ${choices.selected.map(({ effect, patches }) => html`
                    <p key=${effect}><strong>${approvalRuleLabel(effect)}</strong>
                      · ${patches.map(p => p.name === p.id ? p.id : `${p.name} (${p.id})`).join(' · ')}</p>
                  `)}
                  ${choices.unselected === null
                    ? html`<p role="note">패치 또는 도구 설정에 문제가 있어 보이는 규칙만 표시합니다. 빠진 작업은 확인이 필요합니다.</p>`
                    : choices.unselected.length > 0 && html`
                      <p>선택하지 않은 작업 · ${choices.unselected.map(approvalRuleLabel).join(' · ')}</p>
                    `}
                </div>
                <p>실행 시에는 세션의 다른 글, 권한과 도구별 규칙도 확인합니다.
                  Keeper 도구를 거치지 않고 Add-on으로 직접 보낸 이벤트에는 이 규칙이 적용되지 않습니다.</p>
              `}
            `}
      </div>
    `}
  `
}
