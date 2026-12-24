/**
 * What MASC itself calls models for, besides the answers of the Keepers: its internal jobs, and the two that deal
 * with images. A job nobody chose a model for goes by the default order.
 */

import { useLayoutEffect, useRef, useState } from 'react'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { Chain, StepRefusal } from './chain'
import type { Edit } from './edit'
import { InlineField } from './inline-field'
import { JobGap, StuckLine } from './job-gap'
import { setJob, setSeat, type JobSetting } from './job-edits'
import { ownSteps, seatName, type ModelJob, type ModelMediaSeat } from './model-types'
import { useModels } from './models-view'
import { lengthNote, readLength, type Reading } from './readings'
import { CardNote } from './save-note'
import type { Save } from './saving'
import { StepChip } from './step-chip'
import { draftOf, type StepDraft } from './step-draft'
import { Misfit, StepEditor } from './step-editor'
import { keepsOldWays } from './who-uses-edits'
import { counted, jobWords, say, seatKindWords, seatWords, tokenText, tokenWords } from './words'

/** Gives the focus back to the button that opened something, once that is closed. */
function useFocusBack(isOpen: boolean): (element: HTMLElement | null) => void {
  const button = useRef<HTMLElement | null>(null)
  const returns = useRef(false)
  useLayoutEffect(() => {
    if (returns.current && !isOpen) button.current?.focus({ preventScroll: true })
    returns.current = isOpen
  }, [isOpen])
  return (element) => { button.current = element }
}

/** How long an answer may be. An empty field takes away the limit there was. */
function AnswerLength({ job, onClose }: { readonly job: ModelJob; readonly onClose: () => void }) {
  const limit = job.maxOutputTokens ?? null
  const read = (text: string): Reading<number | null> =>
    text.trim() === '' && limit !== null ? { ok: true, value: null } : readLength(text)
  return html`
    <${InlineField}
      label=${say('답 길이', 'Answer length')} head=${say('답 길이', 'Answer length')} isShort=${true} read=${read}
      first=${limit === null ? '' : tokenText(limit)} note=${lengthNote(limit)} onClose=${onClose}
      onSave=${(tokens: number | null, save: (edit: Edit) => void) => save(setJob(job.name, { kind: 'max_output', tokens }))}
    />
  `
}

function JobMenu({ job, onLength }: { readonly job: ModelJob; readonly onLength: () => void }) {
  const { shown, canChange, change } = useModels()
  const { name } = jobWords(job.name)
  const order = shown.defaultOrder
  const saves = (setting: JobSetting) => ({ disabled: !canChange, onSelect: () => { change(setJob(job.name, setting)) } })
  const items: readonly PopoverMenuItem[] = [
    { id: 'length', label: say('답 길이', 'Answer length'), shortcut: typeof job.maxOutputTokens === 'number' ? tokenWords(job.maxOutputTokens) : undefined, onSelect: onLength },
    ...(ownSteps(job).length === 0 || typeof order !== 'string' ? [] : [{
      id: 'follow', label: say(`「${order}」 순서 따르기`, 'Follow the default order'), ...saves({ kind: 'follow', order }),
    }]),
    ...(job.required ? [] : [{
      id: 'enabled', label: say('끄기', 'Turn off'), separatorBefore: true, ...saves({ kind: 'enabled', enabled: false }),
    }]),
  ]
  return html`
    <${PopoverMenu}
      align="right" fitViewport=${true} items=${items}
      ariaLabel=${say(`「${name.ko}」 작업 고치기`, `Change “${name.en}”`)}
      triggerLabel="" triggerIcon=${html`<${ShellIcon} name="more" size=${15} />`} triggerClassName="mdl-close"
    />
  `
}

function JobRow({ job }: { readonly job: ModelJob }) {
  const { mayChange, canChange, change } = useModels()
  const [writes, setWrites] = useState(false)
  // Whether the steps of the default order are laid out here, for the first of them to be changed.
  const [chooses, setChooses] = useState(false)
  const register = useFocusBack(chooses)
  const words = jobWords(job.name)
  return html`
    <li className="mdl-job" data-testid="models-job" data-off=${job.enabled ? undefined : 'true'}>
      <div>
        <h3>${resolveCopy(words.name)}</h3>
        ${words.about && html`<p className="mdl-hint">${resolveCopy(words.about)}</p>`}
      </div>
      <div className="mdl-job-body">
        ${!job.enabled && html`<p className="mdl-hint">${say('꺼 두었습니다.', 'Turned off.')}</p>`}
        ${ownSteps(job).length > 0 || chooses
          ? html`<${Chain} chain=${{ kind: 'job', name: job.name }} answersNow=${job.answersNow} isAwaited=${false} startsOpen=${chooses} onClosed=${() => setChooses(false)} />`
          : job.enabled && html`<${JobGap} job=${job} writes=${writes} onChoose=${() => setChooses(true)} onLength=${() => setWrites(!writes)} register=${register} />`}
        <${StuckLine} job=${job} />
        ${writes && html`<${AnswerLength} job=${job} onClose=${() => setWrites(false)} />`}
        <${CardNote} spot=${`job ${job.name}`} />
      </div>
      ${mayChange && html`
        <div className="mdl-job-side">
          ${job.enabled
            ? html`<${JobMenu} job=${job} onLength=${() => setWrites(true)} />`
            : html`<button
                type="button" className="btn-ghost btn-sm" aria-label=${say(`「${words.name.ko}」 작업 켜기`, `Turn on “${words.name.en}”`)}
                aria-disabled=${!canChange} onClick=${() => change(setJob(job.name, { kind: 'enabled', enabled: true }))}
              >${say('켜기', 'Turn on')}</button>`}
        </div>
      `}
    </li>
  `
}

function SeatRow({ media: { seat: kind, step } }: { readonly media: ModelMediaSeat }) {
  const { stored, mayChange, canChange } = useModels()
  /** The step as it was when the editor was opened, `was: null` for a seat that had none. */
  const [open, setOpen] = useState<{ readonly was: StepDraft | null } | null>(null)
  /** `null` for a seat this build does not know. It is shown, and nothing here can write it. */
  const seat = seatName(kind)
  const words = seatKindWords(kind)
  const name = resolveCopy(words.name)
  const register = useFocusBack(open !== null)
  const close = () => setOpen(null)
  const toggle = seat === null ? undefined : () => setOpen(open === null ? { was: step ? draftOf(stored, step) : null } : null)
  return html`
    <li className="mdl-job" data-testid="models-seat">
      <div>
        <h3>${name}</h3>
        ${words.about && html`<p className="mdl-hint">${resolveCopy(words.about)}</p>`}
      </div>
      <div className="mdl-job-body">
        <ol className="mdl-chain" aria-label=${name}>
          ${step
            ? html`<li><${StepChip}
                step=${step} place=${null} answering=${null} isOpen=${open !== null} onOpen=${toggle} register=${register}
              /></li>`
            : html`<li className="mdl-unset">
                <span className="mdl-hint">${say('정하지 않아 MASC가 고릅니다.', 'Not set, so MASC picks one.')}</span>
                ${mayChange && toggle && html`
                  <button
                    ref=${register} type="button" className="btn-ghost btn-sm" aria-expanded=${open ? 'true' : 'false'}
                    aria-label=${say(`「${words.name.ko}」 모델 고르기`, `Choose a model for “${words.name.en}”`)}
                    onClick=${toggle}
                  >
                    ${say('모델 고르기', 'Choose a model')}
                  </button>
                `}
              </li>`}
        </ol>
        ${step && open === null && html`<${StepRefusal} step=${step} number=${null} />`}
        ${mayChange && open && seat !== null && html`
          <${StepEditor}
            label=${name} first=${open.was ? [open.was] : []} many=${false}
            caller=${{ kind: 'seat', seat }}
            head=${step?.refusal && html`<${Misfit} reason=${step.refusal} />`}
            reach=${() => resolveCopy(seatWords(seat).about)}
            saveLabel=${say('저장', 'Save')}
            acts=${(save: Save) => open.was && html`<button
              type="button" className="btn-ghost" aria-disabled=${!canChange} onClick=${() => save(setSeat(seat, open.was, null), close)}
            >${say('비우기', 'Clear')}</button>`}
            onClose=${close}
            edit=${([draft]: readonly StepDraft[]) => (draft ? setSeat(seat, open.was, draft) : null)}
            onSave=${(edit: Edit, save: Save) => save(edit, close)}
          />
        `}
        ${seat !== null && html`<${CardNote} spot=${`seat ${seat}`} />`}
      </div>
    </li>
  `
}

export function Jobs() {
  const { stored, shown } = useModels()
  if (shown.jobs.length === 0 && shown.media.length === 0) return null
  // Before the first order nothing is to be done about these here: it brings them their models.
  const idle = stored.orders.length === 0 ? stored.jobs.filter((job) => job.enabled && job.steps.length === 0) : []
  const canTakeAll = !keepsOldWays(stored)
  const jobs = shown.jobs.filter((job) => !idle.some(({ name }) => name === job.name))
  return html`
    <section className="mdl-jobs" aria-labelledby="mdl-jobs-title">
      <header className="mdl-section-head">
        <h2 id="mdl-jobs-title">${say('내부 작업', 'Internal jobs')}</h2>
        <p className="mdl-hint">${say('MASC가 뒤에서 하는 일입니다. 모델을 따로 정할 수 있습니다.', 'What MASC does behind the scenes. Each job can have a model of its own.')}</p>
      </header>
      ${idle.length > 0 && html`<p className="mdl-hint">${say(
        `작업 ${idle.length}개는 모델이 없어 아직 돌지 않습니다. ${canTakeAll ? '모든' : '따로 정하지 않은'} Keeper가 쓰는 순서를 만들면 그 순서를 따릅니다.`,
        `Without a model, ${counted(idle.length, 'job')} cannot run yet. Make ${canTakeAll ? 'an order for every Keeper' : 'a default order'}, and it serves ${idle.length === 1 ? 'the job' : 'them'} too.`,
      )}</p>`}
      ${jobs.length + shown.media.length > 0 && html`
        <ul className="mdl-job-list">
          ${jobs.map((job) => html`<${JobRow} key=${job.name} job=${job} />`)}
          ${shown.media.map((media) => html`<${SeatRow} key=${media.seat} media=${media} />`)}
        </ul>
      `}
    </section>
  `
}
