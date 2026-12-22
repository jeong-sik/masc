/** The steps of an order or an internal job, in the order they are called, and the editor of one of them. */

import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { addSteps, chainTarget, moveStep, putStep, removeSteps, stepAt, stepKeys, type StepAt } from './chain-edits'
import { callAt, followersOf, keepersOf, stepsOf, type ChainRef, type ModelJob, type ModelSettings, type ModelStep } from './model-types'
import { modelsLine } from './models-read'
import { restingOn, useModels } from './models-view'
import { refusalsAt } from './refused-steps'
import { StepChip } from './step-chip'
import { draftOf, type StepDraft } from './step-draft'
import { Misfit, StepEditor } from './step-editor'
import { chainWords, counted, say } from './words'

/** Who a change to one step of a list reaches. */
function reachWords(settings: ModelSettings, chain: ChainRef, index: number): string {
  if (chain.kind === 'job') {
    return say('이 작업이 부르는 모델만 바뀝니다. Keeper의 답은 그대로입니다.', 'Only this job calls it. What answers your Keepers stays the same.')
  }
  const count = keepersOf(settings, chain.name).length
  const who = count > 0
    ? index === 0
      ? say(`Keeper ${count}명이 이 모델을 먼저 부릅니다.`, `Called first for ${counted(count, 'Keeper')}.`)
      : say(`Keeper ${count}명이 앞의 모델이 안 될 때 이 모델을 부릅니다.`, `Called for ${counted(count, 'Keeper')} when the ones before it fail.`)
    : settings.spareOrder === chain.name
      ? say('다른 순서가 모두 막혔을 때 부릅니다.', 'Called when every step of another order fails.')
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
  /** The editor closed, saved or not. */
  readonly onClosed?: () => void
}

export function Chain({ chain, answersNow, isAwaited, startsOpen = false, onClosed }: ChainProps) {
  const { shown, entries, mayChange, editable } = useModels()
  const steps = stepsOf(shown, chain) ?? []
  const [open, setOpen] = useState<Open | null>(() => (startsOpen ? openAt(steps, 0) ?? { kind: 'add' } : null))
  const keys = stepKeys(steps)
  const notes = restingOn(entries, chainTarget(chain))
  const where = resolveCopy(chainWords(chain))

  const elements = useRef(new Map<string, HTMLElement>())
  const register = (key: string) => (element: HTMLElement | null) => {
    if (element) elements.current.set(key, element)
    else elements.current.delete(key)
  }
  // A step that was moved with the keys, or whose editor is closed, keeps the focus. A number is a place in the
  // list: a step that was changed has another key.
  const focusNext = useRef<string | number | null>(null)
  useLayoutEffect(() => {
    const next = focusNext.current
    if (next === null) return
    focusNext.current = null
    elements.current.get(typeof next === 'number' ? keys[next] ?? ADD : next)?.focus({ preventScroll: true })
  })

  const move = (from: number, to: number) => {
    const at = stepAt(steps, from)
    const step = steps[from]
    if (!at || !step) return
    if (open === null) focusNext.current = keys[from] ?? null
    void modelsLine.add(moveStep(chain, at, step, to))
  }
  const shut = (next: string | number) => {
    focusNext.current = next
    setOpen(null)
    onClosed?.()
  }
  const close = () => shut(open?.kind === 'step' ? open.key : ADD)

  const index = open?.kind === 'step' ? keys.indexOf(open.key) : -1
  const was = open?.kind === 'step' ? draftOf(shown, open.step) : null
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
              refusals=${refusalsAt(notes, shown, key)}
              isOpen=${i === index}
              onOpen=${() => (i === index ? close() : setOpen(openAt(steps, i)))}
              register=${register(key)}
            />
          </li>
        `
      })}
      ${steps.length === 0 && html`<li className="mdl-unset"><span className="mdl-hint">${say('아직 모델이 없습니다.', 'No model yet.')}</span></li>`}
      ${editable && html`
        <li>
          <button
            ref=${register(ADD)} type="button" className="mdl-add" aria-expanded=${open?.kind === 'add' ? 'true' : 'false'}
            aria-label=${say(`${where}에 모델 더하기`, `Add a model to ${where}`)}
            title=${say('모델 더하기', 'Add a model')}
            onClick=${() => (open?.kind === 'add' ? close() : setOpen({ kind: 'add' }))}
          ><${ShellIcon} name="plus" size=${14} /></button>
        </li>
      `}
    </ol>
    ${mayChange && was && open?.kind === 'step' && html`
      <${StepEditor}
        key=${open.key}
        label=${say(`${where} ${(index === -1 ? open.at.index : index) + 1}번`, `Number ${(index === -1 ? open.at.index : index) + 1} of ${where}`)}
        first=${[was]}
        many=${false}
        use=${chain.kind}
        head=${open.step.refusal && html`<${Misfit} reason=${open.step.refusal} />`}
        reach=${() => reachWords(shown, chain, index === -1 ? open.at.index : index)}
        saveLabel=${say('저장', 'Save')}
        acts=${index !== -1 && steps.length > 1 && html`<${StepActs}
          index=${index} count=${steps.length}
          onMove=${(to: number) => move(index, to)}
          onRemove=${() => {
            void modelsLine.add(removeSteps(chain, [{ at: stepAt(steps, index) ?? open.at, step: open.step }]))
            shut(index)
          }}
        />`}
        onClose=${close}
        onSave=${([draft]: readonly StepDraft[]) => {
          const at = stepAt(steps, index) ?? open.at
          if (draft) void modelsLine.add(putStep(chain, at, was, draft))
          shut(at.index)
        }}
      />
    `}
    ${mayChange && open?.kind === 'add' && html`
      <${StepEditor}
        key=${ADD}
        label=${say(`${where}에 모델 더하기`, `Add a model to ${where}`)}
        first=${[]}
        many=${true}
        use=${chain.kind}
        reach=${(i: number) => reachWords(shown, chain, steps.length + i)}
        saveLabel=${say('더하기', 'Add')}
        onClose=${close}
        onSave=${(drafts: readonly StepDraft[]) => {
          void modelsLine.add(addSteps(chain, drafts))
          close()
        }}
      />
    `}
  `
}

/** Moving and taking out, for a hand that does not drag. */
function StepActs({ index, count, onMove, onRemove }: {
  readonly index: number
  readonly count: number
  readonly onMove: (to: number) => void
  readonly onRemove: () => void
}) {
  // A button that cannot go further stays in the tab order: it was just pressed, and holds the focus.
  const to = (target: number) => () => { if (target >= 0 && target < count) onMove(target) }
  return html`
    <button type="button" className="btn-ghost" onClick=${onRemove}>${say('빼기', 'Take out')}</button>
    <button type="button" className="btn-ghost" aria-disabled=${index === 0 ? 'true' : undefined} onClick=${to(index - 1)}>${say('앞으로', 'Earlier')}</button>
    <button type="button" className="btn-ghost" aria-disabled=${index === count - 1 ? 'true' : undefined} onClick=${to(index + 1)}>${say('뒤로', 'Later')}</button>
  `
}
