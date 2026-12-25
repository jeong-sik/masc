/** A change that is not saved: why, and what the person can do about it. It stands in the form, or at the card, it was made in. */

import { useState, type ReactNode, type SyntheticEvent } from 'react'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { Banner, Blocked } from './blocked'
import { withoutWrong } from './chain-edits'
import type { Edit } from './edit'
import { filledIn, missingOf, MissingNumber, withNumbers } from './missing-number'
import { seatName, type ModelSettings } from './model-types'
import { modelsLine, modelsRead } from './models-read'
import { useModels } from './models-view'
import { spotOf, type Spot } from './parts'
import { reasonsOf } from './refusal-reasons'
import type { Unsaved } from './save-line'
import type { Saving } from './saving'
import { useInSight } from './use-in-sight'
import { GONE, say, UNHEARD } from './words'

function sentenceOf({ edit, why }: Unsaved, stored: ModelSettings): string {
  switch (why.kind) {
    case 'refused':
      return say('아직 저장하지 않았습니다.', 'Not saved yet.')
    case 'overtaken':
      return say('그 사이에 다른 곳에서 여기를 바꿨습니다. 그래도 바꾸시겠습니까?', 'Somebody changed this meanwhile. Change it anyway?')
    case 'gone':
      return resolveCopy(edit.gone ?? GONE)
    case 'failed':
      return typeof stored.changedRevision === 'string'
        ? say('설정 파일이 밖에서 바뀌어 아직 저장하지 않았습니다.', 'Not saved: the settings file was changed outside MASC.')
        : why.message === ''
          ? say('저장되지 않았습니다. 다시 저장하세요.', 'It was not saved. Save it again.')
          : `${say('저장하지 못했습니다.', 'Could not save.')} ${why.message}`
  }
}

function Note({ unsaved, title, number, onNumber, onWithout, children }: {
  readonly unsaved: Unsaved
  /** What the change was, where that is not plain from what is open. */
  readonly title?: string
  /** The number that is missing, as it is written. */
  readonly number: string | null
  readonly onNumber: (text: string) => void
  /** Saves the change without the models that cannot be there. */
  readonly onWithout: (edit: Edit) => void
  readonly children?: ReactNode
}) {
  const { stored, canChange } = useModels()
  const missing = missingOf(stored, unsaved)
  const without = withoutWrong(unsaved, stored)
  const note = useInSight<HTMLDivElement>()
  return html`
    <div ref=${note} className="mdl-note" role="alert" data-testid="models-note">
      <div className="mdl-note-text">
        <p>${title && html`<b>${title}</b>${' '}`}${sentenceOf(unsaved, stored)}</p>
        ${reasonsOf(unsaved.why, stored, unsaved.edit.target).map((reason) => html`<p key=${reason}>${reason}</p>`)}
      </div>
      ${missing && html`<${MissingNumber} missing=${missing} written=${number} onWrite=${onNumber} />`}
      <div className="mdl-note-acts">
        ${without && html`
          <button type="button" className="btn-primary btn-sm" aria-disabled=${!canChange} onClick=${() => onWithout(without.edit)}>
            ${without.count === 1 ? say('이 모델 빼고 저장', 'Save without it') : say(`이 모델 ${without.count}개 빼고 저장`, `Save without these ${without.count}`)}
          </button>
        `}
        ${children}
      </div>
    </div>
  `
}

/** What keeps a form from being saved, above its buttons. */
export function FormNote({ saving }: { readonly saving: Saving }) {
  const { isBlocked, isUnheard } = useModels()
  if (saving.isOut && isUnheard) {
    return html`<${Banner} text=${resolveCopy(UNHEARD)} action=${say('다시 불러오기', 'Reload')} onAct=${() => { void modelsRead.refresh('manual') }} />`
  }
  if (isBlocked) return html`<${Blocked} />`
  return saving.unsaved && html`<${Note} unsaved=${saving.unsaved} number=${saving.number} onNumber=${saving.writeNumber} onWithout=${saving.again} />`
}

/** The cards there are. What none of them stands for is spoken of at the foot of the screen. */
const cardsOf = ({ orders, jobs, media, services }: ModelSettings): readonly Spot[] => [
  ...orders.map(({ name }): Spot => `order ${name}`),
  ...jobs.map(({ name }): Spot => `job ${name}`),
  ...media.flatMap(({ seat }): readonly Spot[] => {
    const name = seatName(seat)
    return name === null ? [] : [`seat ${name}`]
  }),
  ...services.flatMap(({ name, accounts }): readonly Spot[] => [`service ${name}`, ...accounts.map((account): Spot => `account ${account.name}`)]),
]

/** Where the screen says that a change was not saved, `null` when there is nothing to say. */
export function useNoteSpot(): Spot | null {
  const { shown } = useModels()
  const unsaved = modelsLine.unsaved.value
  if (!unsaved) return null
  const spot = spotOf(unsaved.edit.target)
  return cardsOf(shown).includes(spot) ? spot : 'foot'
}

function Unfinished({ unsaved }: { readonly unsaved: Unsaved }) {
  const { stored, change, canChange } = useModels()
  const [number, writeNumber] = useState<string | null>(null)
  const { edit, why } = unsaved
  const missing = missingOf(stored, unsaved)
  const filled = missing && filledIn(missing, number)
  const canRepeat = why.kind === 'failed' || why.kind === 'overtaken'
  return html`
    <form onSubmit=${(event: SyntheticEvent) => {
      event.preventDefault()
      change(filled ? withNumbers(stored, edit, filled) : edit)
    }}>
      <${Note} unsaved=${unsaved} title=${resolveCopy(edit.title)} number=${number} onNumber=${writeNumber} onWithout=${change}>
        ${(missing || canRepeat) && html`
          <button type="submit" className="btn-primary btn-sm" disabled=${missing !== null && filled === null} aria-disabled=${!canChange}>
            ${missing ? say('저장', 'Save') : say('다시 저장', 'Save again')}
          </button>
        `}
        <button type="button" className="btn-ghost btn-sm" onClick=${() => modelsLine.dismissUnsaved()}>${say('닫기', 'Close')}</button>
      <//>
    </form>
  `
}

/** Says at a card that a change of it was not saved, when no form is open that says so. */
export function CardNote({ spot }: { readonly spot: Spot }) {
  const at = useNoteSpot()
  const unsaved = modelsLine.unsaved.value
  return at === spot && unsaved && html`<${Unfinished} unsaved=${unsaved} />`
}
