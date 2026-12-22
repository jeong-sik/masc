/**
 * What MASC itself calls models for, besides the answers of the Keepers: its internal jobs, and the two that deal
 * with images. A job nobody chose a model for goes by the default order.
 */

import { useLayoutEffect, useRef, useState } from 'react'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { Chain } from './chain'
import { EntryNote } from './entry-note'
import { InlineField, lengthNote, readLength, type Reading } from './inline-field'
import { JobGap, StuckLine } from './job-gap'
import { setJob, setSeat } from './job-edits'
import { ownSteps, seatName, type ModelJob, type ModelMediaSeat, type SeatName } from './model-types'
import { modelsLine } from './models-read'
import { restingOn, useModels } from './models-view'
import { refusalsAt, SEAT_STEP } from './refused-steps'
import { StepChip } from './step-chip'
import { draftOf, type StepDraft } from './step-draft'
import { Misfit, StepEditor } from './step-editor'
import { counted, jobWords, say, seatWords, tokenWords } from './words'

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
      first=${limit === null ? '' : tokenWords(limit)} note=${lengthNote(limit)} onClose=${onClose}
      onSave=${(tokens: number | null) => { void modelsLine.add(setJob(job.name, { kind: 'max_output', tokens })) }}
    />
  `
}

function JobMenu({ job, onLength }: { readonly job: ModelJob; readonly onLength: () => void }) {
  const { shown } = useModels()
  const { name } = jobWords(job.name)
  const order = shown.defaultOrder
  const items: readonly PopoverMenuItem[] = [
    { id: 'length', label: say('답 길이', 'Answer length'), shortcut: typeof job.maxOutputTokens === 'number' ? tokenWords(job.maxOutputTokens) : undefined, onSelect: onLength },
    ...(ownSteps(job).length === 0 || typeof order !== 'string' ? [] : [{
      id: 'follow',
      label: say(`「${order}」 순서 따르기`, 'Follow the default order'),
      onSelect: () => { void modelsLine.add(setJob(job.name, { kind: 'follow', order })) },
    }]),
    ...(job.required ? [] : [{
      id: 'enabled',
      label: say('끄기', 'Turn off'),
      separatorBefore: true,
      onSelect: () => { void modelsLine.add(setJob(job.name, { kind: 'enabled', enabled: false })) },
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
  const { entries, editable } = useModels()
  const [writes, setWrites] = useState(false)
  // Whether the steps of the default order are laid out here, for the first of them to be changed.
  const [chooses, setChooses] = useState(false)
  const register = useFocusBack(chooses)
  const words = jobWords(job.name)
  const notes = restingOn(entries, { kind: 'job', job: job.name })
  return html`
    <li className="mdl-job" data-testid="models-job" data-off=${job.enabled ? undefined : 'true'}>
      <div className="mdl-job-name">
        <h3>${resolveCopy(words.name)}</h3>
        ${words.about && html`<p className="mdl-hint">${resolveCopy(words.about)}</p>`}
      </div>
      <div className="mdl-job-body">
        ${!job.enabled
          ? html`<p className="mdl-hint">${say('꺼 두었습니다.', 'Turned off.')}</p>`
          : ownSteps(job).length > 0 || chooses
            ? html`<${Chain} chain=${{ kind: 'job', name: job.name }} answersNow=${job.answersNow} isAwaited=${false} startsOpen=${chooses} onClosed=${() => setChooses(false)} />`
            : html`<${JobGap} job=${job} writes=${writes} onChoose=${() => setChooses(true)} onLength=${() => setWrites(!writes)} register=${register} />`}
        <${StuckLine} job=${job} />
        ${writes && html`<${AnswerLength} job=${job} onClose=${() => setWrites(false)} />`}
        ${notes.map((entry) => html`<${EntryNote} key=${entry.id} entry=${entry} />`)}
      </div>
      ${editable && html`
        <div className="mdl-job-side">
          ${job.enabled
            ? html`<${JobMenu} job=${job} onLength=${() => setWrites(true)} />`
            : html`<button
                type="button" className="btn-ghost btn-sm" aria-label=${say(`「${words.name.ko}」 작업 켜기`, `Turn on “${words.name.en}”`)}
                onClick=${() => { void modelsLine.add(setJob(job.name, { kind: 'enabled', enabled: true })) }}
              >${say('켜기', 'Turn on')}</button>`}
        </div>
      `}
    </li>
  `
}

function SeatRow({ media, seat }: { readonly media: ModelMediaSeat; readonly seat: SeatName }) {
  const { shown, entries, mayChange, editable } = useModels()
  /** The step as it was when the editor was opened, `was: null` for a seat that had none. */
  const [open, setOpen] = useState<{ readonly was: StepDraft | null } | null>(null)
  const words = seatWords(seat)
  const name = resolveCopy(words.name)
  const notes = restingOn(entries, { kind: 'seat', seat })
  const register = useFocusBack(open !== null)
  const { step } = media
  const toggle = () => setOpen(open === null ? { was: step ? draftOf(shown, step) : null } : null)
  return html`
    <li className="mdl-job" data-testid="models-seat">
      <div className="mdl-job-name">
        <h3>${name}</h3>
        <p className="mdl-hint">${resolveCopy(words.about)}</p>
      </div>
      <div className="mdl-job-body">
        <ol className="mdl-chain" aria-label=${name}>
          ${step
            ? html`<li><${StepChip}
                step=${step} place=${null} answering=${null} refusals=${refusalsAt(notes, shown, SEAT_STEP)}
                isOpen=${open !== null} onOpen=${toggle} register=${register}
              /></li>`
            : html`<li className="mdl-unset">
                <span className="mdl-hint">${say('정하지 않아 MASC가 고릅니다.', 'Not set, so MASC picks one.')}</span>
                ${editable && html`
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
        ${mayChange && open && html`
          <${StepEditor}
            label=${name} first=${open.was ? [open.was] : []} many=${false}
            use=${seat}
            head=${step?.refusal && html`<${Misfit} reason=${step.refusal} />`}
            reach=${() => resolveCopy(words.about)}
            saveLabel=${say('저장', 'Save')}
            acts=${open.was && html`<button type="button" className="btn-ghost" onClick=${() => {
              setOpen(null)
              void modelsLine.add(setSeat(seat, open.was, null))
            }}>${say('비우기', 'Clear')}</button>`}
            onClose=${() => setOpen(null)}
            onSave=${([draft]: readonly StepDraft[]) => {
              setOpen(null)
              if (draft) void modelsLine.add(setSeat(seat, open.was, draft))
            }}
          />
        `}
        ${notes.map((entry) => html`<${EntryNote} key=${entry.id} entry=${entry} />`)}
      </div>
    </li>
  `
}

export function Jobs() {
  const { shown } = useModels()
  if (shown.jobs.length === 0 && shown.media.length === 0) return null
  // Before the first order nothing is to be done about these here: it brings them their models.
  const idle = shown.orders.length === 0 ? shown.jobs.filter((job) => job.enabled && job.steps.length === 0) : []
  const jobs = shown.jobs.filter((job) => !idle.includes(job))
  const needLength = idle.filter((job) => job.lacks === 'OUTPUT_LIMIT').map((job) => jobWords(job.name).name)
  return html`
    <section className="mdl-jobs" aria-labelledby="mdl-jobs-title">
      <header className="mdl-section-head">
        <h2 id="mdl-jobs-title">${say('내부 작업', 'Internal jobs')}</h2>
        <p className="mdl-hint">${say('MASC가 뒤에서 하는 일입니다. 모델을 따로 정할 수 있습니다.', 'What MASC does behind the scenes. Each job can have a model of its own.')}</p>
      </header>
      ${idle.length > 0 && html`<p className="mdl-hint">${say(
        `작업 ${idle.length}개는 모델이 없어 아직 돌지 않습니다. 모든 Keeper가 쓰는 순서를 만들면 그 순서를 따릅니다.`,
        `Without a model, ${counted(idle.length, 'job')} cannot run yet. Make an order for every Keeper, and it serves ${idle.length === 1 ? 'the job' : 'them'} too.`,
      )}${needLength.length > 0 && ` ${say(
        `그다음에 ${needLength.map((name) => `「${name.ko}」`).join(', ')} 작업의 답 길이 한도를 적으세요.`,
        `Then set how long the answers of ${needLength.map((name) => `“${name.en}”`).join(' and ')} may be.`,
      )}`}</p>`}
      ${jobs.length + shown.media.length > 0 && html`
        <ul className="mdl-job-list">
          ${jobs.map((job) => html`<${JobRow} key=${job.name} job=${job} />`)}
          ${shown.media.map((media) => {
            const seat = seatName(media.seat)
            return seat && html`<${SeatRow} key=${seat} media=${media} seat=${seat} />`
          })}
        </ul>
      `}
    </section>
  `
}
