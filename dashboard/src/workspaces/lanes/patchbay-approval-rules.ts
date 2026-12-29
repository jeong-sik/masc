import { useCallback, useId, useRef, useState, type Ref, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import type { PatchbayOutsideTextRule as Rule, PatchbaySnapshot } from '../../patchbay/patchbay-model'
import { approvalRuleLabel as label } from '../../lib/patchbay-approval-labels'
import { channelWriterLabels } from '../../lib/patchbay-channel-writers'
import type { NewApprovalRule } from '../../patchbay/patchbay-drafts'
import { SavedApprovalScope, type InspectSavedScope, type SavedRules } from './patchbay-saved-approvals'
import './patchbay-approval-rules.css'

type Policy = NonNullable<PatchbaySnapshot['outsideTextPolicy']>
type Field = 'writers' | 'ask'

const display = (values: readonly string[]) => values.map(label).join(' · ')

export function approvalSummary(rule: Rule) {
  return html`<strong>${rule.keeper}</strong> · ${display(rule.writers)} → ${display(rule.ask)}`
}

// Each row matches independently. Combining two rows field by field would
// ask about writer/action pairs that neither row covered.
export function mergeApprovalRules(stored: readonly Rule[], proposed: readonly Rule[]): readonly Rule[] {
  const sameSet = (a: readonly string[], b: readonly string[]) =>
    a.every(value => b.includes(value)) && b.every(value => a.includes(value))
  const rules = [...stored]
  for (const rule of proposed) {
    if (!rules.some(before => before.keeper === rule.keeper
      && sameSet(before.writers, rule.writers) && sameSet(before.ask, rule.ask))) rules.push(rule)
  }
  return rules
}

/** The form and the rack's unsaved edits use one selection. Only the first
 *  mount can resume the entry from the signed-in session. A different
 *  patch on the same rack starts with no partial selection. */
export function useApprovalEntry(key: string, initial?: NewApprovalRule) {
  const [state, setState] = useState<{ key: string; value: NewApprovalRule | null }>(
    () => ({ key, value: initial ?? null }),
  )
  if (state.key !== key) setState({ key, value: null })
  const adding = state.key === key ? state.value : null
  // A preselected Keeper is not user input, even after a roster refresh.
  const pending = adding && (
    adding.rule.writers.length > 0 || adding.rule.ask.length > 0
    || (adding.rule.keeper !== '' && adding.rule.keeper !== adding.initialKeeper)
  ) ? adding : undefined
  return { adding, pending, setAdding: (value: NewApprovalRule | null) => setState({ key, value }) }
}

interface Props {
  policy: Policy
  saved?: SavedRules
  keepers: readonly string[]
  rules: readonly Rule[]
  enabled: boolean
  editable: boolean
  entry: ReturnType<typeof useApprovalEntry>
  /** The rack can return to the first field of a rule still outside the patch. */
  pendingField?: (field: HTMLSelectElement | null) => void
  detailsRef?: Ref<HTMLDetailsElement>
  inspectRef?: Ref<InspectSavedScope>
  onChange: (rules: readonly Rule[]) => void
}

function options(field: Field, policy: Policy, rule: Rule, change: (rule: Rule) => void, historyId?: string) {
  const values = field === 'writers' ? policy.writers : policy.effects
  const chosen = rule[field]
  return html`
    <fieldset>
      <legend>${field === 'writers' ? '세션에서 읽은 글의 출처' : '실행 전 승인을 받을 작업'}</legend>
      <div className="pb-approval-options">
        ${values.map((name) => html`
          <label key=${name}>
            <input type="checkbox" checked=${chosen.includes(name)}
              aria-describedby=${name === 'unknown' ? historyId : undefined}
              onChange=${(event: SyntheticEvent<HTMLInputElement>) => {
                const selection = new Set(chosen)
                if (event.currentTarget.checked) selection.add(name)
                else selection.delete(name)
                change({ ...rule, [field]: values.filter((value) => selection.has(value)) })
              }} />
            ${label(name)}
          </label>
        `)}
        <button type="button" onClick=${() => change({ ...rule, [field]: values })}>
          전체 선택
        </button>
      </div>
      ${historyId && html`
        <p role="note" id=${historyId}>
          이전 대화에 「${channelWriterLabels.unknown}」으로 남은 글${chosen.includes('unknown')
            ? '도 포함합니다. 내가 한 요청에도 승인을 물을 수 있습니다.'
            : '은 손님이 썼어도 이 규칙에 포함되지 않습니다.'}
        </p>
      `}
    </fieldset>
  `
}

export function approvalProblems(policy: Policy | undefined): readonly string[] {
  if (!policy) return []
  if (!policy.readable) {
    return ['승인 규칙을 모두 읽지 못했습니다. 다른 사람이 쓴 글이 있는 세션은 외부 작업 전에 승인을 요청합니다. 같은 대화에 올리는 글은 이때 묻지 않습니다. 다만 부름 없이 채널 글을 보고 깬 턴이면 올리지 않습니다.']
  }
  return policy.problems
}

export function ApprovalRules({ policy, saved, keepers, rules, enabled, editable, entry, pendingField, detailsRef, inspectRef, onChange }: Props) {
  const id = useId()
  const moveToNewRule = useRef(false)
  const registerPending = useCallback((field: HTMLSelectElement | null) => {
    pendingField?.(field)
    if (field && moveToNewRule.current) {
      moveToNewRule.current = false
      field.focus()
    }
  }, [pendingField])
  if (!editable && rules.length === 0 && (!saved || keepers.length === 0)) return null
  const { adding, setAdding } = entry
  const pending = editable && entry.pending !== undefined
  const start = (initialKeeper: string, writer?: string) => {
    moveToNewRule.current = writer !== undefined
    setAdding({ initialKeeper, rule: { keeper: initialKeeper, writers: writer ? [writer] : [], ask: [] } })
  }

  const form = (rule: Rule, index: number | null) => {
    const change = (next: Rule) => {
      if (index === null) setAdding(adding && { ...adding, rule: next })
      else onChange(rules.map((row, i) => i === index ? next : row))
    }
    const knownKeeper = keepers.includes(rule.keeper)
    const complete = knownKeeper && rule.writers.length > 0 && rule.ask.length > 0
    const historyId = policy.writers.includes('unknown') ? `${id}-history-${index ?? 'new'}` : undefined
    return html`
      <div className="pb-approval-row" key=${index ?? 'new'}>
        <div className="pb-approval-head">
          <label>Keeper
            <select className="pb-dsl-select" value=${rule.keeper}
              ref=${index === null && pending ? registerPending : undefined}
              aria-describedby=${index === null && pending ? id : undefined}
              onChange=${(event: SyntheticEvent<HTMLSelectElement>) =>
                change({ ...rule, keeper: event.currentTarget.value })}>
              <option value="">선택</option>
              ${!knownKeeper && rule.keeper && html`<option value=${rule.keeper}>${rule.keeper} (목록에 없음)</option>`}
              ${keepers.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
            </select>
          </label>
          ${index !== null && html`
            <button type="button" onKeyDown=${preventRepeatedEnter} onClick=${() => onChange(rules.filter((_, i) => i !== index))}>
              규칙 삭제
            </button>
          `}
        </div>
        ${options('writers', policy, rule, change, historyId)}
        ${options('ask', policy, rule, change)}
        ${complete
          ? html`<p>${approvalSummary(rule)}</p>`
          : html`<p role="status">Keeper와 출처, 작업을 각각 선택해 주세요.</p>`}
        ${index === null && pending && html`
          <p id=${id}>아직 패치에 없는 규칙입니다. 「패치에 추가」를 누른 뒤 패치를 저장하세요.</p>
        `}
        ${index === null && html`
          <div className="pb-approval-actions">
            <button type="button" disabled=${!complete} onClick=${() => {
              onChange([...rules, rule])
              setAdding(null)
            }}>패치에 추가</button>
            <button type="button" onClick=${() => setAdding(null)}>취소</button>
          </div>
        `}
      </div>
    `
  }

  return html`
    <div className="pb-approval">
      <details ref=${detailsRef}>
        <summary>도구 실행 승인 · 이 패치 ${rules.length}개${!enabled && ' · 패치 꺼짐'}${pending && ' · 새 규칙 입력 중'}</summary>
        <div className="pb-approval-body">
          <p>켜진 패치의 규칙 중 하나라도 해당하면 도구 실행 전에 한 번 묻습니다.
            ${policy.effects.includes('answers_here') && html`「${label('answers_here')}」는 도구로 올리는 글, 이모지 반응, 질문 카드에 적용됩니다.`}
            최종 답장 검토는 답장 케이블에서 따로 설정합니다.</p>
          ${rules.map((rule, index) => editable
            ? form(rule, index)
            : html`<p key=${index}>${approvalSummary(rule)}</p>`)}
          ${editable && (adding !== null ? form(adding.rule, null)
            : html`<button type="button" disabled=${keepers.length === 0}
                onClick=${() => start(keepers.length === 1 ? keepers[0]! : '')}>
                승인 규칙 추가
              </button>`)}
          ${editable && keepers.length === 0 && html`<p>등록한 Keeper가 없습니다.</p>`}
          ${saved && keepers.length > 0 && html`
            <${SavedApprovalScope} saved=${saved} policy=${policy} keepers=${keepers} inspectRef=${inspectRef}
              editor=${editable && adding === null ? { rules, start } : undefined} />
          `}
        </div>
      </details>
    </div>
  `
}
