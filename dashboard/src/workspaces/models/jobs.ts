/**
 * What MASC itself calls models for, besides the answers of the Keepers: its internal jobs, and the two that deal
 * with images. A job nobody chose a model for goes by the default order. Of those somebody does now, and those that are
 * off, only the names are listed, and each opens its own row.
 */

import { useEffect, useLayoutEffect, useRef, useState, type ReactNode, type Ref } from 'react'
import { flushSync } from 'react-dom'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { navigate } from '../../routes/router'
import { ShellIcon } from '../../shell/icons'
import { Chain, StepRefusal } from './chain'
import { stepKeys } from './chain-edits'
import type { Edit } from './edit'
import { InlineField } from './inline-field'
import { allRun, isAway, isToSettle, isUnfilled, isVacant, JobGap, stuckWords, waitsForAnOrder } from './job-gap'
import { setJob, setSeat, type JobSetting } from './job-edits'
import { jobPlaces } from './job-places'
import { callAt, hasJobTable, ownSteps, seatName, type ModelJob, type ModelMediaSeat, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { lengthNote, readLength, type Reading } from './readings'
import type { Spot } from './parts'
import { CardNote, useNoteSpot } from './save-note'
import type { Save } from './saving'
import { isJobFound, isSeatFound, sought } from './sought'
import { StepChip } from './step-chip'
import { draftOf, type StepDraft } from './step-draft'
import { Misfit, StepEditor } from './step-editor'
import { accountName, counted, jobWords, modelWords, say, seatKindWords, seatWords, tokenText, tokenWords } from './words'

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
      label=${say('출력 길이', 'Output length')} head=${say('출력 길이', 'Output length')} isShort=${true} read=${read}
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
  // To an Add-on's job without a table a length alone would also give the default order, so that is offered by its name.
  const hasNoTable = !hasJobTable(job)
  const goesBy: readonly PopoverMenuItem[] = [
    ...(hasNoTable ? [] : [{
      id: 'length', label: say('출력 길이', 'Output length'), shortcut: typeof job.maxOutputTokens === 'number' ? tokenWords(job.maxOutputTokens) : undefined, onSelect: onLength,
    }]),
    ...((ownSteps(job).length === 0 && !hasNoTable) || typeof order !== 'string' ? [] : [{
      id: 'follow', label: say(`「${order}」 순서 따르기`, 'Follow the default order'), ...saves({ kind: 'follow', order }),
    }]),
  ]
  const { did, settings } = jobPlaces(job.name)
  const elsewhere: readonly PopoverMenuItem[] = [
    ...(did === null ? [] : [{ id: 'did', label: say('한 일 보기', 'See what it did'), onSelect: () => navigate(did) }]),
    ...(settings === null ? [] : [{
      id: 'settings', label: say(`「${settings.name.ko}」 설정`, `${settings.name.en} settings`), onSelect: () => navigate(settings.path),
    }]),
  ]
  const items: readonly PopoverMenuItem[] = [
    ...goesBy,
    ...elsewhere.map((item, index) => ({ ...item, separatorBefore: index === 0 && goesBy.length > 0 })),
    ...(job.required || !job.enabled ? [] : [{
      id: 'enabled', label: say('끄기', 'Turn off'), separatorBefore: goesBy.length + elsewhere.length > 0, ...saves({ kind: 'enabled', enabled: false }),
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

/** Brings the title of a row into sight with the focus on it, once a person asked for the row. */
function goToRow(title: HTMLHeadingElement | undefined) {
  title?.focus({ preventScroll: true })
  title?.scrollIntoView({ block: 'center' })
}

function JobRow({ job, stuck, isFolded, title }: {
  readonly job: ModelJob
  /** Why nobody does it now. */
  readonly stuck: string | null
  readonly isFolded: boolean
  readonly title: Ref<HTMLHeadingElement>
}) {
  const { shown, mayChange, canChange, change } = useModels()
  const [writes, setWrites] = useState(false)
  // Whether the steps of the default order are laid out here, for the first of them to be changed.
  const [chooses, setChooses] = useState(false)
  const register = useFocusBack(chooses)
  const words = jobWords(job.name)
  const about = [job.description, words.about && resolveCopy(words.about)].filter(Boolean).join(' ')
  // While a job is off and has no model to go by, the server takes nothing else about it.
  const takesSettings = job.enabled || job.steps.length > 0
  return html`
    <li className="mdl-job" data-testid="models-job" data-undone=${isToSettle(shown, job) || undefined} hidden=${isFolded} data-off=${job.enabled ? undefined : 'true'}>
      <div>
        <h3 ref=${title} tabIndex=${-1}>${resolveCopy(words.name)}</h3>
        ${about && html`<p className="mdl-hint">${about}</p>`}
      </div>
      <div className="mdl-job-body">
        ${!job.enabled && html`<p className="mdl-hint">${say('꺼 두었습니다.', 'Turned off.')}</p>`}
        ${ownSteps(job).length > 0 || chooses
          ? html`<${Chain} chain=${{ kind: 'job', name: job.name }} answersNow=${job.answersNow} isAwaited=${true} startsOpen=${chooses} onClosed=${() => setChooses(false)} />`
          : html`<${JobGap} job=${job} writes=${writes} onChoose=${() => setChooses(true)} onLength=${() => setWrites(!writes)} register=${register} />`}
        ${stuck !== null && html`<p className="mdl-stuck">${stuck}</p>`}
        ${writes && html`<${AnswerLength} job=${job} onClose=${() => setWrites(false)} />`}
        <${CardNote} spot=${`job ${job.name}`} />
      </div>
      ${mayChange && html`
        <div className="mdl-job-side">
          ${!job.enabled && html`<button
            type="button" className="btn-ghost btn-sm" aria-label=${say(`「${words.name.ko}」 작업 켜기`, `Turn on “${words.name.en}”`)}
            aria-disabled=${!canChange} onClick=${() => change(setJob(job.name, { kind: 'enabled', enabled: true }))}
          >${say('켜기', 'Turn on')}</button>`}
          ${takesSettings && html`<${JobMenu} job=${job} onLength=${() => setWrites(true)} />`}
        </div>
      `}
    </li>
  `
}

const keyOf = (step: ModelMediaSeat['step']): string | undefined => stepKeys(step ? [step] : [])[0]

/**
 * The model MASC finds for a seat by itself: while nobody chose one, and to make images also while the chosen
 * one is away. The server says it of the settings it runs, so nothing is said while a change waits to be saved.
 */
function pickedWords(stored: ModelSettings, { seat: kind, step }: ModelMediaSeat): string | null {
  const saved = stored.media.find(({ seat }) => seat === kind)
  if (!saved || !stored.running || keyOf(saved.step) !== keyOf(step)) return null
  const named = saved.picked && { model: modelWords(saved.picked), account: accountName(stored, saved.picked.account) }
  if (!saved.step) {
    return named
      ? say(`지금은 ${named.model.ko}, ${named.account.ko}입니다.`, `Right now it is ${named.model.en} on the ${named.account.en}.`)
      : say('지금은 호출할 수 있는 모델이 없습니다.', 'No model can be called right now.')
  }
  if (kind !== 'MAKES_IMAGES' || !isAway(saved)) return null
  return named
    ? say(`지금 대신 호출하는 모델은 ${named.model.ko}, ${named.account.ko}입니다.`, `For now ${named.model.en} on the ${named.account.en} is called instead.`)
    : say('지금은 대신 호출하는 모델이 없습니다.', 'No other model is called instead right now.')
}

function SeatRow({ media, isFolded, title }: { readonly media: ModelMediaSeat; readonly isFolded: boolean; readonly title: Ref<HTMLHeadingElement> }) {
  const { seat: kind, step, answersNow } = media
  const { stored, mayChange, canChange } = useModels()
  /** The step as it was when the editor was opened, `was: null` for a seat that had none. */
  const [open, setOpen] = useState<{ readonly was: StepDraft | null } | null>(null)
  /** `null` for a seat this build does not know. It is shown, and nothing here can write it. */
  const seat = seatName(kind)
  const found = pickedWords(stored, media)
  const words = seatKindWords(kind)
  const name = resolveCopy(words.name)
  const register = useFocusBack(open !== null)
  const close = () => setOpen(null)
  const toggle = seat === null ? undefined : () => setOpen(open === null ? { was: step ? draftOf(stored, step) : null } : null)
  return html`
    <li className="mdl-job" data-testid="models-seat" data-undone=${isVacant(media) || undefined} hidden=${isFolded}>
      <div>
        <h3 ref=${title} tabIndex=${-1}>${name}</h3>
        ${words.about && html`<p className="mdl-hint">${resolveCopy(words.about)}</p>`}
      </div>
      <div className="mdl-job-body">
        <ol className="mdl-chain" aria-label=${name}>
          ${step
            ? html`<li><${StepChip}
                step=${step} place=${null} answering=${callAt([step], answersNow) ?? null} isOpen=${open !== null} onOpen=${toggle} register=${register}
              /></li>`
            : html`<li className="mdl-unset">
                <span className="mdl-hint">${say('정하지 않아 MASC가 고릅니다.', 'Not set, so MASC picks one.')} ${found}</span>
                ${mayChange && toggle && html`
                  <button
                    ref=${register} type="button" className="btn-ghost btn-sm" aria-expanded=${open ? 'true' : 'false'}
                    aria-label=${say(`「${words.name.ko}」 모델 선택`, `Choose a model for “${words.name.en}”`)}
                    onClick=${toggle}
                  >
                    ${say('모델 선택', 'Choose a model')}
                  </button>
                `}
              </li>`}
        </ol>
        ${step && open === null && html`<${StepRefusal} step=${step} number=${null} />`}
        ${step && found && html`<p className="mdl-hint">${found}</p>`}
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

/** A job that is on and has no model at all, or has one the server goes past for its settings. */
const wantsModel = (job: ModelJob): boolean =>
  job.enabled && !job.followsDefault && (job.steps.length === 0 || job.steps.some(({ refusal }) => refusal))

/** A row of the list, and whether a person has something to do or to know there. */
interface Row {
  readonly spot: Spot
  /** What it is called by while it is folded away. */
  readonly name: string
  /** What an Add-on says of its job, which tells more than the name does. */
  readonly about: string | null
  readonly asks: boolean
  /** Whether it has the words that are looked for. */
  readonly isFound: boolean
  readonly draw: (isFolded: boolean, title: Ref<HTMLHeadingElement>) => ReactNode
}

export function Jobs({ linked }: {
  /** The job a link on another screen led to. */
  readonly linked?: string | undefined
}) {
  const { stored, shown, now } = useModels()
  const noteSpot = useNoteSpot()
  const looks = sought.value
  const [all, setAll] = useState(false)
  /** The rows that asked for a person, or a person asked for, since the screen was opened. None goes away under their hands. */
  const [asked, setAsked] = useState<ReadonlySet<Spot>>(new Set())
  const titles = useRef(new Map<Spot, HTMLHeadingElement>())
  useEffect(() => {
    if (linked !== undefined) goToRow(titles.current.get(`job ${linked}`))
  }, [linked])
  if (shown.jobs.length === 0 && shown.media.length === 0) return null
  const idle = stored.jobs.filter((job) => waitsForAnOrder(stored, job))
  const jobs = shown.jobs.filter((job) => !idle.some(({ name }) => name === job.name))
  const rows: readonly Row[] = [
    ...jobs.map((job): Row => {
      const spot: Spot = `job ${job.name}`
      const stuck = stuckWords(stored, job.name, now)
      const isLinked = job.name === linked
      return {
        spot,
        name: resolveCopy(jobWords(job.name).name),
        about: job.description ?? null,
        asks: isLinked || noteSpot === spot || wantsModel(job) || stored.jobs.some((entry) => entry.name === job.name && isToSettle(stored, entry)),
        isFound: looks === null || isLinked || noteSpot === spot || isJobFound(looks, shown, job),
        draw: (isFolded, title) => html`<${JobRow} key=${spot} job=${job} stuck=${stuck} isFolded=${isFolded} title=${title} />`,
      }
    }),
    ...shown.media.map((media): Row => {
      const spot: Spot = `seat ${media.seat}`
      const name = seatName(media.seat)
      return {
        spot,
        name: resolveCopy(seatKindWords(media.seat).name),
        about: null,
        asks: stored.media.some((entry) => entry.seat === media.seat && (isAway(entry) || isUnfilled(stored, entry))) || (name !== null && noteSpot === `seat ${name}`),
        isFound: looks === null || (name !== null && noteSpot === `seat ${name}`) || isSeatFound(looks, shown, media),
        draw: (isFolded, title) => html`<${SeatRow} key=${spot} media=${media} isFolded=${isFolded} title=${title} />`,
      }
    }),
  ]
  const asking = rows.filter(({ asks, spot }) => asks && !asked.has(spot))
  if (asking.length > 0) setAsked(new Set([...asked, ...asking.map(({ spot }) => spot)]))
  const isQuiet = ({ asks, spot }: Row) => !asks && !asked.has(spot)
  const quiet = rows.filter(isQuiet)
  const isAll = quiet.length === rows.length
  const isFolded = (row: Row) => (looks === null ? !all && isQuiet(row) : !row.isFound)
  const holdTitle = (spot: Spot) => (title: HTMLHeadingElement | null) => {
    if (title) titles.current.set(spot, title)
    else titles.current.delete(spot)
  }
  /** Shows the row a person asked for by its name. The button that was pressed is gone then, so the focus goes to the title of the row. */
  const call = (spot: Spot) => {
    flushSync(() => setAsked(new Set([...asked, spot])))
    goToRow(titles.current.get(spot))
  }
  return html`
    <section className="mdl-jobs" hidden=${looks !== null && !rows.some(({ isFound }) => isFound)} aria-labelledby="mdl-jobs-title">
      <header className="mdl-section-head">
        <h2 id="mdl-jobs-title" tabIndex=${-1}>${say('내부 작업', 'Internal jobs')}</h2>
        <p className="mdl-hint">${say('MASC가 뒤에서 하는 일입니다. 모델을 따로 정할 수 있습니다.', 'What MASC does behind the scenes. Each job can have a model of its own.')} ${allRun(stored) && say('지금 멈춘 작업은 없습니다.', 'No job is stopped right now.')}</p>
      </header>
      ${idle.length > 0 && looks === null && html`<p className="mdl-hint">${say(
        `작업 ${idle.length}개는 모델이 없어 아직 돌지 않습니다. 모든 Keeper가 쓰는 순서를 만들면 그 순서를 따릅니다.`,
        `Without a model, ${counted(idle.length, 'job')} cannot run yet. Make an order for every Keeper, and it serves ${idle.length === 1 ? 'the job' : 'them'} too.`,
      )}</p>`}
      <ul className="mdl-job-list" hidden=${rows.every(isFolded)}>${rows.map((row) => row.draw(isFolded(row), holdTitle(row.spot)))}</ul>
      ${quiet.length > 0 && looks === null && html`
        <div className="mdl-folded">
          ${!all && html`<ul className="mdl-toggles">${quiet.map(({ spot, name, about }) => html`
            <li key=${spot}><button type="button" className="mdl-toggle" onClick=${() => call(spot)}>
              ${about === null ? name : html`${about} <span className="mdl-hint">${name}</span>`}
            </button></li>
          `)}</ul>`}
          <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
            ${all
              ? isAll ? say('작업 접기', 'Hide the jobs') : say('다른 작업 접기', 'Hide the other jobs')
              : isAll ? say(`작업 ${quiet.length}개 모두 보기`, `Show ${counted(quiet.length, 'job')}`)
                : say(`다른 작업 ${quiet.length}개 모두 보기`, `Show ${counted(quiet.length, 'other job')}`)}
          </button>
        </div>
      `}
    </section>
  `
}
