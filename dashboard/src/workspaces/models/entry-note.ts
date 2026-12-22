/** An edit that is not saved: why, and what the person can do about it. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { chainOf, removeSteps } from './chain-edits'
import type { Entry, EntryState } from './entries'
import { missingOf, MissingNumber } from './missing-number'
import type { ModelSettings } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { staysOnScreen } from './parts'
import { refusalWords } from './refusal-words'
import { isOfTarget, refusalsOf, saidAt, wrongModels } from './refused-steps'
import { placeOf, type Refusal, type RefusedPlace } from './refusals'
import { chainWords, say, seatWords } from './words'

interface Reason {
  readonly text: string
  /** The word on the button that sends it again, or `null` when sending it again cannot help. */
  readonly again: string | null
}

/** What it asks for is set somewhere else, and then the same edit can be saved. */
const isPutRightElsewhere = ({ code }: Refusal): boolean =>
  code === 'count_missing' || code === 'deadline_missing' || code === 'accounts_undecided'

/** `isDrawn` says whether the screen still shows what the person made of it, or went back to what is saved. */
function reasonOf(state: EntryState, isDrawn: boolean): Reason {
  switch (state.kind) {
    case 'refused':
      return {
        text: isDrawn ? say('아직 저장하지 않았습니다.', 'Not saved yet.') : say('저장하지 않았습니다.', 'Not saved.'),
        again: state.refusals.every(isPutRightElsewhere) ? say('다시 저장', 'Save again') : null,
      }
    case 'overtaken':
      return {
        text: isDrawn
          ? say(
              '그 사이에 다른 곳에서 여기를 바꿨습니다. 지금 보이는 대로 저장할까요?',
              'Somebody changed this meanwhile. Save it the way it looks now?',
            )
          : say('그 사이에 다른 곳에서 먼저 바꿨습니다. 그래도 저장할까요?', 'Somebody else changed it first. Save your change anyway?'),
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

/** Whether where a refusal belongs is plain from where the note stands. */
const isPlain = (place: RefusedPlace, { edit: { target } }: Entry): boolean =>
  isOfTarget(place, target) && (place.kind === 'seat' || place.step === null)

/** How many places a reason names. Of more, the rest are counted. */
const PLACES_NAMED = 3

function placesWords(places: readonly string[]): string {
  if (places.length === 0) return ''
  const named = places.length > PLACES_NAMED ? places.slice(0, PLACES_NAMED - 1) : places
  const rest = places.length - named.length
  return `${named.join(', ')}${rest > 0 ? say(` 외 ${rest}곳`, ` and ${rest} more`) : ''}: `
}

/** The reasons that no step says itself, each once with the places it holds for. One limit can be too low for every step there is. */
function reasonsOf(entry: Entry, stored: ModelSettings, shown: ModelSettings, isAtFoot: boolean): readonly string[] {
  const places = new Map<string, readonly string[]>()
  for (const refusal of refusalsOf(entry)) {
    if (!isAtFoot && saidAt(refusal, entry, shown) !== null) continue
    const place = placeOf(refusal)
    const reason = resolveCopy(refusalWords(refusal, stored))
    places.set(reason, [...places.get(reason) ?? [], ...(place && (isAtFoot || !isPlain(place, entry)) ? [placeWords(place)] : [])])
  }
  return [...places].map(([reason, where]) => placesWords(where) + reason)
}

/**
 * Saves the list without the models that cannot be in it. A job that takes over the steps of the default order can
 * have some nobody chose for it: while it followed that order, the server left them out by itself.
 */
function WithoutThem({ entry }: { readonly entry: Entry }) {
  const { shown } = useModels()
  const chain = chainOf(entry.edit.target)
  const wrong = wrongModels(entry, shown)
  if (chain === null || wrong.length === 0) return null
  return html`
    <button type="button" className="btn-primary btn-sm" onClick=${() => { void modelsLine.add(removeSteps(chain, wrong)) }}>
      ${wrong.length === 1 ? say('이 모델 빼고 저장', 'Save without it') : say(`이 모델 ${wrong.length}개 빼고 저장`, `Save without these ${wrong.length}`)}
    </button>
  `
}

export interface EntryNoteProps {
  readonly entry: Entry
  /** The note stands at the foot of the screen, and not with what it is about. */
  readonly isAtFoot?: boolean
  /** Hears what became of the edit when it was sent again from here. */
  readonly onSent?: (state: EntryState) => void
}

export function EntryNote({ entry, isAtFoot = false, onSent }: EntryNoteProps) {
  const { stored, shown } = useModels()
  const { edit, state } = entry
  const isDrawn = staysOnScreen(edit.target) && state.kind !== 'gone'
  const { text, again } = reasonOf(state, isDrawn)
  const waitsForFile = state.kind === 'held' && typeof stored.changedRevision === 'string'
  const missing = missingOf(stored, entry)
  const sent = (answer: Promise<EntryState>) => { void answer.then(onSent) }
  return html`
    <div className="mdl-note" role="alert" data-testid="models-entry-note">
      <div className="mdl-note-text">
        <p>${(isAtFoot || !isDrawn) && html`<b>${resolveCopy(edit.title)}</b>${' '}`}${text}</p>
        ${reasonsOf(entry, stored, shown, isAtFoot).map((reason) => html`<p key=${reason}>${reason}</p>`)}
      </div>
      ${missing
        ? html`<${MissingNumber} key=${missing.of} missing=${missing} onSent=${sent} onDiscard=${() => modelsLine.drop(entry.id)} />`
        : html`
          <div className="mdl-note-acts">
            ${again !== null && !waitsForFile && html`
              <button type="button" className="btn-primary btn-sm" onClick=${() => sent(modelsLine.retry(entry.id))}>${again}</button>
            `}
            <${WithoutThem} entry=${entry} />
            <button type="button" className="btn-ghost btn-sm" onClick=${() => modelsLine.drop(entry.id)}>
              ${again === null && !isDrawn ? say('닫기', 'Close') : say('그만두기', 'Discard')}
            </button>
          </div>
        `}
    </div>
  `
}
