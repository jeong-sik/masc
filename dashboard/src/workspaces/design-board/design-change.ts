/** A change to a draft: one that is there, or a screen that the person brings along. */

import type { Signal } from '@preact/signals-react'
import { useEffect, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { designDraftLink } from '../../routes/paths'
import type { Card, Draft } from './design-answers'
import type { Board } from './design-board'
import { BringPlace } from './design-bring'
import { faceOf, whyNoPicture } from './design-frames'
import { Leaf } from './design-leaf'
import { beginning } from './design-note'
import { referenceOf } from './design-reference'
import { RevisionRequest } from './design-revision'
import { troubleIn } from './design-store'

// An option is one line.
const NOTE_IN_A_LIST = 40

export interface Original { readonly design: string; readonly draft: number | null }

function Face({ board: { installationId, shelf }, design, draft }: { board: Board; design: string; draft: Draft }) {
  const shot = faceOf(draft)
  const missing = whyNoPicture(draft)
  const sha = shot?.picture
  useEffect(() => sha === undefined ? undefined : shelf.want([sha]), [shelf, sha])
  return html`
    <a className="db-leaves db-loose" href=${`#${designDraftLink(installationId, design, draft.n)}`} aria-label=${`시안 ${draft.n} 보기`}>
      <${Leaf} shelf=${shelf} shot=${shot}>${missing !== null && html`<span>${missing}</span>`}<//>
    </a>`
}

export function ChangeDraft({ board, designs, choice, onFiles, onScreen }: {
  board: Board; designs: readonly Card[]; choice: Signal<Original>
  onFiles: (files: readonly File[]) => void; onScreen: (path: string) => void
}) {
  const { design, draft } = choice.value
  const name = design === '' ? undefined : design
  useEffect(() => name === undefined ? undefined : board.store.watchDesign(name), [board.store, name])
  const reading = name === undefined ? undefined : board.store.design(name).value
  const error = reading && troubleIn(reading)
  const loaded = reading?.kind === 'known' && !error ? reading.value : undefined
  const selected = loaded?.drafts.find(row => row.n === draft)
  // The list of designs may not have the one yet that was begun a moment ago.
  const isListed = name === undefined || designs.some(row => row.design === name)
  return html`
    ${(designs.length > 0 || name !== undefined) && html`
      <div className="db-start-choices">
        <label>디자인
          <select value=${design} onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
            choice.value = { design: currentTarget.value, draft: null }
          }}>
            <option value="">디자인 선택</option>
            ${!isListed && html`<option value=${name}>${name}</option>`}
            ${designs.map(row => html`<option key=${row.design} value=${row.design}>${row.design} · ${row.brief}</option>`)}
          </select>
        </label>
        <label>기준 시안
          <select value=${selected?.n ?? ''} disabled=${!loaded}
            onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
              const chosen = loaded?.drafts.find(row => String(row.n) === currentTarget.value)
              choice.value = { design, draft: chosen?.n ?? null }
            }}>
            <option value="">시안 선택</option>
            ${loaded?.drafts.map(row => html`<option key=${row.n} value=${row.n}>시안 ${row.n}${row.note && ' · ' + beginning(row.note, NOTE_IN_A_LIST)}</option>`)}
          </select>
        </label>
      </div>`}
    ${reading?.kind === 'unread' && html`<p role="status">시안을 읽고 있습니다.</p>`}
    ${error && html`<p role="alert">${error} <button type="button" onClick=${board.refresh}>다시 읽기</button></p>`}
    ${loaded && selected && html`
      <div className="db-original">
        <${Face} board=${board} design=${design} draft=${selected} />
        <${RevisionRequest} board=${board} design=${loaded} draft=${selected.n} reference=${referenceOf(board, design).value} />
      </div>`}
    <${BringPlace} board=${board} design=${design} small=${name !== undefined} onFiles=${onFiles} onScreen=${onScreen}
      onPick=${(begun: Original) => { choice.value = begun }} />`
}
