/** A request to change a drawing is an ordinary message, separate from the answer to a round. */

import { signal, type Signal } from '@preact/signals-react'
import type { ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { isPersonKeeper } from '../keepers/keeper-access'
import type { KeeperRosterItem } from '../keepers/types'
import { conversation, receipt, send, useRecipients, type RequestState, type Writing } from './design-request'
import type { Pin } from './design-answers'
import type { Board } from './design-board'
import { moveReader } from './design-readers'
import type { Reference } from './design-reference'
import type { Design } from './design-store'

interface Revision extends Writing {
  readonly recipient?: string
  readonly text: string
  readonly omitted: readonly number[]
  readonly include: Reference | null
}

type RevisionState = RequestState<Revision>
const blank: Revision = { kind: 'writing', text: '', omitted: [], include: null }
// Changing the comparison or revisiting this drawing must not lose an outstanding request's identity.
const requests = new WeakMap<Board, Map<string, Signal<RevisionState>>>()

function requestOf(board: Board, design: string, draft: number): Signal<RevisionState> {
  const here = requests.get(board) ?? new Map<string, Signal<RevisionState>>()
  requests.set(board, here)
  const key = JSON.stringify([design, draft])
  const request = here.get(key) ?? signal<RevisionState>(blank)
  here.set(key, request)
  return request
}

const trimmed = (value: string | undefined) => value?.trim() ?? ''

/** Element and text target recorded with a pin, formatted for both checkbox labels and Keeper prompts. */
export function pinContext(pin: Pick<Pin, 'mark' | 'on'>): string {
  const mark = trimmed(pin.mark)
  const on = trimmed(pin.on)
  if (mark !== '' && on !== '') return `${mark} 「${on}」`
  if (mark !== '') return mark
  if (on !== '') return `「${on}」`
  return ''
}

export function pinLabel(pin: Pick<Pin, 'frame' | 'mark' | 'on' | 'say'>): string {
  const context = pinContext(pin)
  return context === '' ? `${pin.frame} · ${pin.say}` : `${pin.frame} · ${context} · ${pin.say}`
}

/** Who can be asked for a change, the Keeper that made the design first. A design that a person began has no such Keeper:
 *  everybody can be asked there, and comes in with the letter. Not a personal one, whose name is for its owner. */
export function revisionRecipients(
  { owner, readers }: Pick<Design, 'owner' | 'readers'>,
  people: readonly Pick<KeeperRosterItem, 'name' | 'ownership'>[] = [],
): readonly string[] {
  const everybody = people.flatMap(({ name, ownership }) => (isPersonKeeper(ownership) ? [] : [name]))
    .sort((one, other) => one.localeCompare(other, 'ko'))
  const names = owner === null ? [...readers, ...everybody] : [owner, ...readers]
  return [...new Set(names.filter(name => name !== ''))]
}

export function messageOf(design: string, draft: number, pins: readonly Pin[], words: string, include: Reference | null): string {
  return [
    `Design Studio의 ${design}/${draft}에서 출발해 새 시안을 만들어 주세요.`,
    '원본과 수정안을 보드에 함께 올려 제가 고르게 해 주세요. 내보내거나 프로젝트 코드를 바꾸지 마세요.',
    ...pins.map(pin => {
      const context = pinContext(pin)
      const detail = context === '' ? '' : ` (${context})`
      return `• ${pin.frame} 화면 (${pin.x}, ${pin.y})에 남긴 메모${detail} — ${pin.say}`
    }),
    words.trim(),
    include?.link ? `참고할 원본 — ${include.link.href}` : '',
    include?.image ? '첨부한 화면도 참고해 주세요.' : '',
  ].filter(Boolean).join('\n')
}

export function RevisionRequest({ board, design, draft, reference }: {
  board: Board; design: Design; draft: number; reference: Reference | null
}) {
  const { owner, readers } = design
  const request = requestOf(board, design.design, draft)
  const state = request.value
  const { roster, people, nobody } = useRecipients()
  const candidates = revisionRecipients(design, people)
  const body = () => {
    if (state.kind !== 'writing') return receipt(request, state, blank, people)
    // Nobody yet, in a design that a person has just begun.
    const recipient = state.recipient ?? owner ?? readers[0]
    // Who can be asked there is known once the list of Keepers is.
    const removed = (owner !== null || roster.kind === 'value') && recipient !== undefined && !candidates.includes(recipient)
    const keeper = removed ? undefined : people.find(one => one.name === recipient)?.name
    const comesIn = keeper === undefined || keeper === owner || readers.includes(keeper) ? undefined
      : () => moveReader(board, design.design, keeper, true)
    const words = board.pins.of(design.design).filter(one => one.draft === draft)
    const pins = words.flatMap(({ way }) => way.kind === 'kept' ? [way.pin] : [])
    const selected = pins.filter(pin => !state.omitted.includes(pin.id))
    const include = reference === state.include ? reference : null
    const ready = keeper !== undefined && (selected.length > 0 || state.text.trim() !== '')
    const isChosen = recipient !== undefined && !removed
    return html`
      <strong>시안 ${draft} · ${isChosen ? `${recipient}에게 수정 요청` : '수정 요청'}</strong>
      <p>원본을 유지하고 새 시안을 요청합니다.${comesIn && ' 받는 Keeper는 이 디자인을 보고 고칠 수 있게 됩니다.'}</p>
      ${(!isChosen || candidates.length > 1) && html`
        <label className="db-revision-recipient">
          <span>받는 Keeper</span>
          <select aria-label="받는 Keeper" value=${isChosen ? recipient : ''}
            onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
              request.value = {
                ...blank,
                text: state.text,
                omitted: state.omitted,
                include: state.include,
                recipient: currentTarget.value,
              }
            }}>
            ${!isChosen && html`<option value="" disabled>Keeper 선택</option>`}
            ${candidates.map(name => html`
              <option key=${name} value=${name}>
                ${name === owner ? `${name} (만든 Keeper)` : name}
              </option>`)}
          </select>
        </label>`}
      ${pins.map(pin => html`
        <label key=${pin.id}>
          <input type="checkbox" checked=${!state.omitted.includes(pin.id)}
            onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
              request.value = { ...state, omitted: currentTarget.checked
                ? state.omitted.filter(id => id !== pin.id) : [...state.omitted, pin.id] }
            }} />
          <span>${pinLabel(pin)}</span>
        </label>`)}
      ${words.length > pins.length && html`<p role="status">아직 저장되지 않은 메모는 보내지 않습니다.</p>`}
      <textarea className="db-words" rows="2" aria-label="수정할 내용" placeholder="어떻게 바꿀까요?"
        value=${state.text} onInput=${({ currentTarget }: ChangeEvent<HTMLTextAreaElement>) => {
          request.value = { ...state, text: currentTarget.value }
        }}></textarea>
      ${reference && html`
        <label><input type="checkbox" checked=${include !== null}
          onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
            request.value = { ...state, include: currentTarget.checked ? reference : null }
          }} />
          <span>참고 자료 함께 보내기 · ${[reference.image?.file.name, reference.link?.href].filter(Boolean).join(' · ')}</span>
        </label>`}
      ${state.error && html`<p role="alert">${state.error}</p>`}
      ${removed && html`<p role="alert">선택한 Keeper가 ${owner === null ? 'Keeper' : '공유'} 목록에서 빠졌습니다. 받는 Keeper를 다시 선택해 주세요.</p>`}
      ${recipient === undefined && (nobody ?? (candidates.length === 0 && html`<p role="alert">들일 수 있는 Keeper가 없습니다.</p>`))}
      ${isChosen && keeper === undefined && (roster.kind === 'loading'
        ? html`<p role="status">받을 Keeper를 확인하고 있습니다.</p>`
        : html`<p role="alert">${recipient}와 대화할 수 있는지 확인하지 못했습니다.</p>`)}
      <div className="db-reference-row">
        <button type="button" className="db-key" disabled=${!ready} onClick=${() => {
          if (!ready) return
          const message = messageOf(design.design, draft, selected, state.text, include)
          void send(request, state, keeper, message, include?.image?.file, comesIn)
        }}>수정 요청 보내기</button>
        ${keeper !== undefined && conversation(keeper)}
      </div>`
  }
  return html`<div className="db-hand db-revision" role="group" aria-label="시안 수정 요청">${body()}</div>`
}
