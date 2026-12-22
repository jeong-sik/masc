/** An edit that is not saved: why, and what the person can do about it. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { chainOf, removeSteps, stepAt } from './chain-edits'
import type { Entry } from './edit-line'
import { missingOf, MissingNumber } from './missing-number'
import { stepsOf } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { refusalWords } from './refusal-words'
import { isOfTheModel, placeOf, type Refusal, type RefusedPlace } from './refusals'
import { chainWords, say, seatWords } from './words'

interface Reason {
  readonly text: string
  /** The word on the button that sends it again, or `null` when sending it again cannot help. */
  readonly again: string | null
}

/** What it asks for is set somewhere else, and then the same edit can be saved. */
const isPutRightElsewhere = ({ code }: Refusal): boolean =>
  code === 'count_missing' || code === 'deadline_missing' || code === 'accounts_undecided'

function reasonOf(entry: Entry): Reason {
  const { state } = entry
  switch (state.kind) {
    case 'refused':
      return {
        text: say('아직 저장하지 않았습니다.', 'Not saved yet.'),
        again: state.refusals.every(isPutRightElsewhere) ? say('다시 저장', 'Save again') : null,
      }
    case 'overtaken':
      return {
        text: say(
          '그 사이에 다른 곳에서 여기를 바꿨습니다. 지금 보이는 대로 저장할까요?',
          'Somebody changed this meanwhile. Save it the way it looks now?',
        ),
        again: say('저장', 'Save'),
      }
    case 'gone':
      return { text: say('바꾸려던 것이 그 사이에 없어졌습니다.', 'What you were changing is gone.'), again: null }
    case 'held':
      return {
        text: say('설정 파일이 밖에서 바뀌어 아직 저장하지 않았습니다.', 'Not saved: the settings file was changed outside MASC.'),
        again: say('저장', 'Save'),
      }
    case 'failed':
      return {
        text: say('저장하지 못했습니다.', 'Could not save.') + (state.message ? ` ${state.message}` : ''),
        again: say('다시 저장', 'Save again'),
      }
    case 'waiting':
    case 'sending':
    case 'saved':
      return { text: '', again: null }
  }
}

function placeWords(place: RefusedPlace): string {
  if (place.kind === 'seat') return resolveCopy(seatWords(place.seat).name)
  const where = resolveCopy(chainWords(place))
  return place.step === null ? where : `${where} ${say(`${place.step + 1}번`, `number ${place.step + 1}`)}`
}

/** Whether a refusal is about the list, or the seat, whose card the note is on. */
function isOnCard(place: RefusedPlace, { edit: { target } }: Entry): boolean {
  switch (target.kind) {
    case 'order':
      return place.kind === 'order' && place.name === target.order
    case 'job':
      return place.kind === 'job' && place.name === target.job
    case 'seat':
      return place.kind === 'seat' && place.seat === target.seat
    case 'order_name':
    case 'service':
    case 'account':
    case 'keepers':
    case 'default':
    case 'spare':
    case 'cap':
    case 'model':
      return false
  }
}

/** Whether a step on that card already says it. */
function isSaidAtStep(refusal: Refusal, entry: Entry): boolean {
  const place = placeOf(refusal)
  return place !== null && isOnCard(place, entry) && (place.kind === 'seat' || place.step !== null)
}

/** The steps no setting helps, when they are all that is wrong. */
function wrongModels(entry: Entry): readonly number[] {
  if (entry.state.kind !== 'refused') return []
  const { refusals } = entry.state
  const steps = refusals.flatMap((refusal) => {
    const place = isOfTheModel(refusal) && isSaidAtStep(refusal, entry) ? placeOf(refusal) : null
    return place === null || place.kind === 'seat' || place.step === null ? [] : [place.step]
  })
  return steps.length === refusals.length ? [...new Set(steps)] : []
}

/**
 * Saves the list without the models that cannot be in it. A job that takes over the steps of the default order can
 * have some nobody chose for it: while it followed that order, the server left them out by itself.
 */
function WithoutThem({ entry }: { readonly entry: Entry }) {
  const { shown } = useModels()
  const chain = chainOf(entry.edit.target)
  const steps = chain ? stepsOf(shown, chain) ?? [] : []
  const wrong = wrongModels(entry).flatMap((index) => {
    const at = stepAt(steps, index)
    const step = steps[index]
    return at && step ? [{ at, step }] : []
  })
  if (chain === null || wrong.length === 0 || wrong.length === steps.length) return null
  return html`
    <button type="button" className="btn-primary btn-sm" onClick=${() => { void modelsLine.add(removeSteps(chain, wrong)) }}>
      ${wrong.length === 1 ? say('이 모델 빼고 저장', 'Save without it') : say(`이 모델 ${wrong.length}개 빼고 저장`, `Save without these ${wrong.length}`)}
    </button>
  `
}

export function EntryNote({ entry }: { readonly entry: Entry }) {
  const { stored } = useModels()
  const { text, again } = reasonOf(entry)
  const refusals = entry.state.kind === 'refused' ? entry.state.refusals.filter((refusal) => !isSaidAtStep(refusal, entry)) : []
  const waitsForFile = entry.state.kind === 'held' && typeof stored.changedRevision === 'string'
  const missing = missingOf(stored, entry)
  return html`
    <div className="mdl-note" role="alert" data-testid="models-entry-note">
      <div className="mdl-note-text">
        <p>${text}</p>
        ${refusals.map((refusal, index) => {
          const place = placeOf(refusal)
          return html`<p key=${index}>${place && !isOnCard(place, entry) && `${placeWords(place)}: `}${resolveCopy(refusalWords(refusal, stored))}</p>`
        })}
      </div>
      ${missing
        ? html`<${MissingNumber} key=${missing.of} entry=${entry} missing=${missing} />`
        : html`
          <div className="mdl-note-acts">
            ${again !== null && !waitsForFile && html`
              <button type="button" className="btn-primary btn-sm" onClick=${() => modelsLine.retry(entry.id)}>${again}</button>
            `}
            <${WithoutThem} entry=${entry} />
            <button type="button" className="btn-ghost btn-sm" onClick=${() => modelsLine.drop(entry.id)}>
              ${entry.state.kind === 'gone' ? say('닫기', 'Close') : say('그만두기', 'Discard')}
            </button>
          </div>
        `}
    </div>
  `
}

/** The refusals of an edit that name one step. */
export function refusalsAt(entry: Entry | undefined, step: number): readonly Refusal[] {
  if (entry?.state.kind !== 'refused') return []
  return entry.state.refusals.filter((refusal) => {
    const place = placeOf(refusal)
    return place !== null && isSaidAtStep(refusal, entry) && (place.kind === 'seat' || place.step === step)
  })
}
