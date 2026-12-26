/** The steps of an order or an internal job, in the order they are called, and the editor of one of them. */

import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { addSteps, locate, moveStep, putStep, removeSteps, stepAt, stepKeys, type StepAt } from './chain-edits'
import type { Edit } from './edit'
import { callAt, followersOf, keepersOf, stepsOf, type ChainRef, type ModelJob, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import type { Save } from './saving'
import { StepChip } from './step-chip'
import { draftOf, type StepDraft } from './step-draft'
import { Misfit, StepEditor } from './step-editor'
import { chainWords, counted, GONE, say } from './words'

/** Who a change to one step of a list reaches. When the model itself is changed elsewhere too, a job is not alone with it. */
function reachWords(settings: ModelSettings, chain: ChainRef, index: number, isShared: boolean): string | null {
  if (chain.kind === 'job') {
    return isShared ? null : say('이 작업이 호출하는 모델만 바뀝니다. Keeper의 응답은 그대로입니다.', 'Only this job calls it. What answers your Keepers stays the same.')
  }
  const count = keepersOf(settings, chain.name).length
  const who = count > 0
    ? index === 0
      ? say(`Keeper ${count}명이 이 모델을 먼저 호출합니다.`, `Called first for ${counted(count, 'Keeper')}.`)
      : say(`Keeper ${count}명이 앞의 모델이 안 될 때 이 모델을 호출합니다.`, `Called for ${counted(count, 'Keeper')} when the ones before it fail.`)
    : settings.spareOrder === chain.name
      ? say('한 순서의 모델이 모두 안 되면 그 순서의 Keeper가 여기로 넘어옵니다.', 'Called when every step of another order fails.')
      : say('이 순서를 쓰는 Keeper가 아직 없습니다.', 'No Keeper uses this order yet.')
  const jobs = followersOf(settings, chain.name).length
  return jobs === 0 ? who : `${who} ${say(
    `내부 작업 ${jobs}개${count > 0 ? '도' : '가'} 이 순서를 따릅니다.`,
    `Followed by ${counted(jobs, 'internal job')}${count > 0 ? ' too' : ''}.`,
  )}`
}

/** The step being edited is held as it was opened, so it is still there when somebody else moves or changes it. */
type Open =
  | { readonly kind: 'step'; readonly key: string; readonly at: StepAt; readonly step: ModelStep }
  | { readonly kind: 'add' }

const ADD = 'add'

function openAt(steps: readonly ModelStep[], index: number): Open | null {
  const at = stepAt(steps, index)
  const step = steps[index]
  const key = stepKeys(steps)[index]
  return at && step && key !== undefined ? { kind: 'step', key, at, step } : null
}

export interface ChainProps {
  readonly chain: ChainRef
  readonly answersNow: ModelJob['answersNow']
  /** Whether somebody waits for its answers. Of a list nobody waits on, only a later step that answers is worth saying. */
  readonly isAwaited: boolean
  /** Starts with the first step open, or with one to add, for a list that is only there to be changed. */
  readonly startsOpen?: boolean
  readonly onOpened?: () => void
  /** The editor closed, saved or not. */
  readonly onClosed?: () => void
}

/** What is wrong with a step the server goes past for its settings, and what puts it right, as the server says it. */
export function StepRefusal({ step, number }: { readonly step: ModelStep; readonly number: number | null }) {
  if (!step.refusal) return null
  return html`<p className="mdl-stuck mdl-refusal">${number !== null && say(`${number}번: `, `Number ${number}: `)}${step.refusal}</p>`
}

export function Chain({ chain, answersNow, isAwaited, startsOpen = false, onOpened, onClosed }: ChainProps) {
  const { stored, shown, mayChange, change } = useModels()
  const steps = stepsOf(shown, chain) ?? []
  const [open, setOpen] = useState<Open | null>(() => (startsOpen ? openAt(steps, 0) ?? { kind: 'add' } : null))
  const keys = stepKeys(steps)
  const saved = stepsOf(stored, chain) ?? []
  const where = resolveCopy(chainWords(chain))

  const elements = useRef(new Map<string, HTMLElement>())
  const register = (key: string) => (element: HTMLElement | null) => {
    if (element) elements.current.set(key, element)
    else elements.current.delete(key)
  }
  // A step whose editor is closed gets the focus. A number is a place in the list: a step that was changed has another key.
  const focusNext = useRef<string | number | null>(null)
  useLayoutEffect(() => {
    const next = focusNext.current
    if (next === null) return
    focusNext.current = null
    elements.current.get(typeof next === 'number' ? keys[next] ?? ADD : next)?.focus({ preventScroll: true })
  })

  const moving = (from: number, to: number): Edit | null => {
    const at = stepAt(steps, from)
    const step = steps[from]
    return at && step ? moveStep(chain, at, step, to) : null
  }
  const move = (from: number, to: number) => {
    const edit = moving(from, to)
    if (edit) change(edit)
  }
  const start = (next: Open | null) => {
    setOpen(next)
    onOpened?.()
  }
  const shut = (next: string | number) => {
    focusNext.current = next
    setOpen(null)
    onClosed?.()
  }
  const close = () => shut(open?.kind === 'step' ? open.key : ADD)

  // The step being edited is found by what it is. While what becomes of it is on its way it has another key, and stands
  // where the saved one does.
  const savedAt = open?.kind === 'step' ? locate(saved, open.at) : -1
  const openedAt = open?.kind !== 'step' ? -1
    : keys.includes(open.key) || steps.length !== saved.length ? keys.indexOf(open.key) : savedAt
  return html`
    <ol className="mdl-chain" aria-label=${where}>
      ${steps.map((step, i) => {
        const key = keys[i] ?? ''
        return html`
          <li key=${key}>
            ${i > 0 && html`<span className="mdl-then" aria-hidden="true"><${ShellIcon} name="chevron" size=${12} /></span>`}
            <${StepChip}
              step=${step} place=${{ chain, index: i, keys, onMove: move }}
              answering=${answersNow?.step === i && (isAwaited || i > 0) ? callAt(steps, answersNow) ?? null : null}
              isOpen=${i === openedAt}
              onOpen=${() => (i === openedAt ? close() : start(openAt(steps, i)))}
              register=${register(key)}
            />
          </li>
        `
      })}
      ${steps.length === 0 && html`<li className="mdl-unset"><span className="mdl-hint">${say('아직 모델이 없습니다.', 'No model yet.')}</span></li>`}
      ${mayChange && html`
        <li>
          <button
            ref=${register(ADD)} type="button" className="mdl-add" aria-expanded=${open?.kind === 'add' ? 'true' : 'false'}
            aria-label=${say(`${where}의 맨 뒤에 모델 더하기`, `Add a model at the end of ${where}`)}
            title=${say('맨 뒤에 모델 더하기', 'Add a model at the end')}
            onClick=${() => (open?.kind === 'add' ? close() : start({ kind: 'add' }))}
          ><${ShellIcon} name="plus" size=${14} /></button>
        </li>
      `}
    </ol>
    ${steps.map((step, i) => i !== openedAt && html`<${StepRefusal} key=${keys[i]} step=${step} number=${i + 1} />`)}
    ${mayChange && open?.kind === 'step' && html`
      <${OpenStep}
        key=${open.key} chain=${chain} open=${open} index=${openedAt === -1 ? open.at.index : openedAt}
        count=${savedAt === -1 ? 0 : saved.length}
        moving=${moving} onShut=${shut}
      />
    `}
    ${mayChange && open?.kind === 'add' && html`
      <${StepEditor}
        key=${ADD}
        label=${say(`${where}의 맨 뒤에 모델 더하기`, `Add a model at the end of ${where}`)}
        first=${[]}
        many=${true}
        from=${saved.length}
        caller=${chain}
        reach=${(i: number, isShared: boolean) => reachWords(stored, chain, saved.length + i, isShared)}
        saveLabel=${say('더하기', 'Add')}
        onClose=${close}
        edit=${(drafts: readonly StepDraft[]) => addSteps(chain, drafts)}
        onSave=${(edit: Edit, save: Save) => save(edit, close)}
      />
    `}
  `
}

/** The editor of one step. It is held to the step as it was opened. */
function OpenStep({ chain, open, index, count, moving, onShut }: {
  readonly chain: ChainRef
  readonly open: Extract<Open, { readonly kind: 'step' }>
  /** Where the step is now. */
  readonly index: number
  /** How many steps it can be moved among. None once somebody has taken it out. */
  readonly count: number
  readonly moving: (from: number, to: number) => Edit | null
  /** Closes the editor and gives the focus to a step, by its key or its place. */
  readonly onShut: (next: string | number) => void
}) {
  const { stored, canChange } = useModels()
  const where = resolveCopy(chainWords(chain))
  const was = draftOf(stored, open.step)
  const at = { ...open.at, index }
  // A button that cannot go further stays in the tab order: it was just pressed, and holds the focus.
  const act = (to: number, label: string, save: Save) => {
    const edit = to >= 0 && to < count ? moving(index, to) : null
    return html`<button type="button" className="btn-ghost" aria-disabled=${!edit || !canChange} onClick=${() => { if (edit) save(edit) }}>${label}</button>`
  }
  return html`
    <${StepEditor}
      label=${say(`${where} ${index + 1}번`, `Number ${index + 1} of ${where}`)}
      first=${[was]}
      many=${false}
      caller=${chain}
      head=${open.step.refusal && html`<${Misfit} reason=${open.step.refusal} />`}
      isReady=${count > 0}
      reach=${(_: number, isShared: boolean) => (count > 0 ? reachWords(stored, chain, index, isShared) : resolveCopy(GONE))}
      saveLabel=${say('저장', 'Save')}
      acts=${(save: Save) => count > 1 && html`
        <button
          type="button" className="btn-ghost" aria-disabled=${!canChange}
          onClick=${() => save(removeSteps(chain, [{ at, step: open.step }]), () => onShut(index))}
        >${say('제거', 'Remove')}</button>
        ${act(index - 1, say('한 칸 앞으로', 'Earlier'), save)}
        ${act(index + 1, say('한 칸 뒤로', 'Later'), save)}
      `}
      onClose=${() => onShut(open.key)}
      edit=${([draft]: readonly StepDraft[]) => (draft ? putStep(chain, at, was, draft) : null)}
      onSave=${(edit: Edit, save: Save) => save(edit, () => onShut(index))}
    />
  `
}
