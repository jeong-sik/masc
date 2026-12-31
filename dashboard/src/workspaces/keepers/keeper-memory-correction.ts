/**
 * The form a person corrects one ordinary memory in.
 *
 * The typed text lives only here. A save that did not go through leaves the
 * form open, so the text can be changed, sent again or copied. The list behind
 * it is read again meanwhile; the form keeps the memory it was opened on.
 *
 * The form stays open while a save is pending. If navigation unmounts it,
 * the save still belongs to the session and its answer comes as a toast.
 */

import '../../styles/features/keeper-form-helpers.css'
import { useEffect, useId, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { createPortal } from 'react-dom'
import { DialogOverlay } from '../../components/common/dialog'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { randomUuid } from '../../lib/uuid'
import { pushShellToast } from '../../shell/shell-state'
import { postKeeperMemoryCorrection, type MemoryCorrectionAnswer } from './keeper-memory-actions-api'
import type { RichOrdinaryMemoryFact } from './keeper-memory-graph-data'
import { pendingRecovery, recoveryMessage, retractionInFlight, startRetraction } from './keeper-retraction-recovery'

export const retainedSummaryNotice = '기존 작업 요약은 그대로 남았습니다.'

const TEXT_ROWS = 6

type Unsaved = Exclude<MemoryCorrectionAnswer, { readonly kind: 'corrected' | 'already_corrected' }>

function unsavedText(answer: Unsaved): string {
  switch (answer.kind) {
    case 'not_current':
      return '그사이 이 기억이 바뀌거나 없어져 저장하지 않았습니다. 목록에서 지금 기억을 다시 열어 고치세요.'
    case 'refused':
      return answer.text
    case 'recovery':
      return recoveryMessage(answer.receipt)
    case 'unanswered':
      return '저장됐는지 답을 받지 못했습니다. 다시 저장해도 두 번 고쳐지지 않습니다.'
  }
}

/**
 * The derived facts the server takes out together with `memoryId`: the ones
 * left without a derivation whose premises are all in Memory.
 */
function restingOn(facts: readonly RichOrdinaryMemoryFact[], memoryId: string): readonly RichOrdinaryMemoryFact[] {
  const supported = new Set<string>()
  let resting = facts.filter(fact => fact.memory_id !== memoryId)
  let before: number
  do {
    before = resting.length
    resting = resting.filter(({ memory_id, basis }) => {
      const holds = basis.kind !== 'derived'
        || basis.derivations.some(derivation => derivation.premiseIds.every(id => supported.has(id)))
      if (holds) supported.add(memory_id)
      return !holds
    })
  } while (resting.length < before)
  return resting
}

export function KeeperMemoryCorrection({ keeper, fact, facts, onChanged, onClose }: {
  readonly keeper: string
  readonly fact: RichOrdinaryMemoryFact
  /** The ordinary facts in Memory now. */
  readonly facts: readonly RichOrdinaryMemoryFact[]
  /** Memory is, or may be, no longer what `facts` says. */
  readonly onChanged: () => void
  readonly onClose: () => void
}) {
  const heading = useId()
  const hint = useId()
  const errId = useId()
  const field = useRef<HTMLTextAreaElement>(null)
  const mounted = useRef(false)
  const [planId] = useState(() => `dashboard-correct-${randomUuid()}`)
  const [text, setText] = useState(fact.claim)
  const [saving, setSaving] = useState(false)
  const [unsaved, setUnsaved] = useState<Unsaved | null>(null)
  const resting = useMemo(() => restingOn(facts, fact.memory_id), [facts, fact.memory_id])

  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  // A retraction that was sent before the form opened can need a recovery too.
  const recovery = pendingRecovery(keeper, 'ordinary')
  const problem = unsaved ? unsavedText(unsaved) : recovery && recoveryMessage(recovery)
  const claim = text.trim()
  const canSave = claim !== '' && claim !== fact.claim.trim() && unsaved?.kind !== 'not_current'
    && !retractionInFlight(keeper) && !recovery

  const save = async () => {
    const finish = canSave ? startRetraction(keeper, 'ordinary') : null
    if (!finish) return
    const epoch = currentSessionEpoch()
    setSaving(true)
    setUnsaved(null)
    const answer = await postKeeperMemoryCorrection(keeper, { plan_id: planId, memory_id: fact.memory_id, claim })
    if (!finish(answer.kind === 'recovery' ? answer.receipt : undefined) || !isEpochCurrent(epoch)) return
    // `onClose` closes the form on the screen now, which can be another one.
    const open = mounted.current
    if (answer.kind === 'corrected' || answer.kind === 'already_corrected') {
      if (answer.kind === 'already_corrected') {
        pushShellToast('같은 내용의 기억이 이미 있습니다. 새로 기록하지 않았습니다.', 'info')
      } else {
        const notes = ['기억을 고쳤습니다.']
        if (answer.lostSupport > 0) notes.push(`근거를 잃은 기억 ${answer.lostSupport}건이 함께 빠졌습니다.`)
        if (answer.workingStateRetained) notes.push(retainedSummaryNotice)
        pushShellToast(notes.join(' '), 'success')
      }
      if (open) onClose()
      onChanged()
      return
    }
    if (open) {
      setSaving(false)
      setUnsaved(answer)
    } else {
      pushShellToast(unsavedText(answer), 'error')
    }
    if (answer.kind === 'not_current' || answer.kind === 'unanswered') onChanged()
  }

  // Escape and a press outside the form do not throw typed text away.
  const dismiss = () => { if (!saving && text === fact.claim) onClose() }

  return createPortal(html`
    <${DialogOverlay} labelledBy=${heading} describedBy=${hint} initialFocusRef=${field}
      onClose=${dismiss} overlayClass="kp-modal-backdrop" panelClass="kp-modal">
      <h2 id=${heading}>기억 고치기</h2>
      <textarea ref=${field} className="kp-textarea" aria-label="기억 내용" rows=${TEXT_ROWS}
        aria-invalid=${unsaved?.kind === 'refused' && unsaved.invalidInput ? 'true' : undefined}
        aria-describedby=${problem ? `${hint} ${errId}` : hint}
        value=${text} readOnly=${saving}
        onInput=${(event: SyntheticEvent<HTMLTextAreaElement>) => {
          setText(event.currentTarget.value)
          if (unsaved?.kind === 'refused' && unsaved.invalidInput) setUnsaved(null)
        }}
        onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
          if (isImeComposing(event) || event.repeat || !(event.metaKey || event.ctrlKey) || event.key !== 'Enter') return
          if (!canSave || saving) return
          event.preventDefault()
          void save()
        }}></textarea>
      <p id=${hint}>현재 기억을 고칩니다. 이전 글은 「바뀐 기억」에 남고, 기존 대화와 작업 요약에는 이전 내용이 남을 수 있습니다.${
        fact.basis.kind === 'derived' && ' 이 기억은 다른 기억에서 끌어냈습니다. 그중에 공개되지 않은 기억이 있으면, 고친 글도 그 기억이 빠질 때 함께 빠집니다.'}</p>
      ${resting.length > 0 && html`
        <div className="ap-error sev-warn">
          <p>이 기억을 근거로 한 기억 ${resting.length}건도 함께 빠집니다.</p>
          <ul className="kp-disc-list">${resting.map(({ memory_id, claim: lost }) => html`<li key=${memory_id} className="kp-wrap-text">${lost}</li>`)}</ul>
        </div>
      `}
      ${problem && html`<div id=${errId} className="ap-error" role="alert">${problem}</div>`}
      <div className="kp-lifecycle-bar">
        <button type="button" className="btn-primary" disabled=${!canSave} onClick=${() => void save()}>
          ${saving ? html`<${InlineSpinner} size="xs" /> 저장 중…` : '저장'}
        </button>
        <button type="button" className="btn-ghost" disabled=${saving} onClick=${onClose}>그만두기</button>
      </div>
    <//>
  `, document.body)
}
