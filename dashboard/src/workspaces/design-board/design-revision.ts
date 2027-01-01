/** A request to change a drawing is an ordinary message, separate from the answer to a round. */

import { signal, type Signal } from '@preact/signals-react'
import type { ChangeEvent, KeyboardEvent as ReactKeyboardEvent } from 'react'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { conversation, receipt, send, useRecipients, type RequestState, type Writing } from './design-request'
import type { Pin } from './design-answers'
import type { Board } from './design-board'
import { admit, freshDesign, guestsFor } from './design-readers'
import type { Reference } from './design-reference'
import type { Design, DesignStore } from './design-store'

interface Revision extends Writing {
  readonly recipient: string | null
  /** Looks at the draft for the one that changes it. */
  readonly critic: string | null
  readonly text: string
  /** The words whose tick the person changed. Those of people are ticked from the start, and those of Keepers are not. */
  readonly changed: readonly number[]
  readonly include: Reference | null
}

type RevisionState = RequestState<Revision>
const blank: Revision = { kind: 'writing', recipient: null, critic: null, text: '', changed: [], include: null }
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

const isTicked = ({ changed }: Revision, { id, who }: Pin) => changed.includes(id) !== (who === undefined)

const trimmed = (value: string | undefined) => value?.trim() ?? ''

/** Element and text target recorded with a pin, formatted for both checkbox labels and Keeper prompts. */
export function pinContext(pin: Pick<Pin, 'mark' | 'picked' | 'on'>): string {
  const mark = trimmed(pin.mark ?? pin.picked)
  const on = trimmed(pin.on)
  if (mark !== '' && on !== '') return `${mark} 「${on}」`
  if (mark !== '') return mark
  if (on !== '') return `「${on}」`
  return ''
}

export function pinLabel(pin: Pick<Pin, 'who' | 'frame' | 'mark' | 'picked' | 'on' | 'say'>): string {
  return [pin.who ?? '', pin.frame, pinContext(pin), pin.say].filter(Boolean).join(' · ')
}

/** Keep the author first in the list. A new request starts without a recipient. */
export function revisionRecipients({ owner, readers }: Pick<Design, 'owner' | 'readers'>): readonly string[] {
  const seen = new Set<string>()
  const list: string[] = []
  for (const name of [owner, ...readers]) {
    if (name !== '' && !seen.has(name)) {
      seen.add(name)
      list.push(name)
    }
  }
  return list
}

export function messageOf(
  design: string, draft: number, pins: readonly Pin[], words: string, include: Reference | null, critic: string | null,
): string {
  return [
    `Design Studio의 ${design}/${draft}에서 출발해 새 시안을 만들어 주세요.`,
    critic === null ? '' : `고치기 전에 한 번, 고친 뒤에 한 번 ${critic}에게 시안을 보여 주고 의견을 들어 주세요. ${critic} Keeper는 이 디자인에 이미 들어와 있습니다. 의견이 오지 않으면 의견 없이 고치고, 그렇게 했다고 알려 주세요.`,
    '원본과 수정안을 보드에 함께 올려 제가 고르게 해 주세요. 내보내거나 프로젝트 코드를 바꾸지 마세요.',
    ...pins.map(pin => {
      const context = pinContext(pin)
      const detail = context === '' ? '' : ` (${context})`
      const line = `• ${pin.frame} 화면 (${pin.x}, ${pin.y})에 남긴 ${pin.who === undefined ? '' : `${pin.who}의 `}메모${detail} — ${pin.say}`
      // A line without the name of its Keeper reads as the words of the person.
      return pin.who === undefined ? line : line.replace(/[\r\n\u2028\u2029]+/gu, ' ')
    }),
    words.trim(),
    include?.link ? `참고할 원본 — ${include.link.href}` : '',
    include?.image ? '첨부한 화면도 참고해 주세요.' : '',
  ].filter(Boolean).join('\n')
}

async function confirmRecipients(store: DesignStore, name: string, recipient: string, critic: string | null) {
  const current = await freshDesign(store, name).catch(() => null)
  if (!current) return '이 디자인의 최신 Keeper 명단을 확인하지 못했습니다.'
  const names = revisionRecipients(current)
  if (!names.includes(recipient)) return `${recipient}에게는 이 디자인을 보낼 수 없습니다.`
  if (critic !== null && !names.includes(critic)) return `이 디자인의 명단에서 ${critic}을 찾을 수 없습니다.`
  return null
}

export function RevisionRequest({ board, design, draft, reference }: {
  board: Board; design: Design; draft: number; reference: Reference | null
}) {
  const { owner, readers } = design
  const candidates = revisionRecipients(design)
  const request = requestOf(board, design.design, draft)
  const state = request.value
  const { roster, people } = useRecipients()
  const reachable = people.filter(one => candidates.includes(one.name))
  const body = () => {
    if (state.kind !== 'writing') return receipt(request, state, blank, reachable)
    const removed = state.recipient !== null && !candidates.includes(state.recipient)
    const recipient = reachable.find(one => one.name === state.recipient)
    const critics = recipient !== undefined && roster.kind === 'value' ? guestsFor(roster.data.rows, [recipient.name]) : []
    const critic = critics.find(({ name, paused }) => name === state.critic && !paused)?.name ?? null
    /** Chosen, and since then paused or gone. */
    const missed = critic === null && recipient !== undefined && roster.kind === 'value' ? state.critic : null
    /** Comes in with the request, to look at the draft, and stays. */
    const guest = critic !== null && critic !== owner && !readers.includes(critic) ? critic : null
    const words = board.pins.of(design.design).filter(one => one.draft === draft)
    const pins = words.flatMap(({ way }) => way.kind === 'kept' ? [way.pin] : [])
    const selected = pins.filter(pin => isTicked(state, pin))
    const include = reference === state.include ? reference : null
    const ready = recipient !== undefined && (selected.length > 0 || state.text.trim() !== '' || critic !== null)
    const submitRevision = () => {
      if (!ready) return
      const message = messageOf(design.design, draft, selected, state.text, include, critic)
      void send(request, state, recipient.name, message, include?.image?.file, {
        prepare: guest === null ? undefined : () => admit(board, design.design, guest, true),
        check: () => confirmRecipients(board.store, design.design, recipient.name, critic),
      })
    }
    return html`
      <div className="db-revision-who">
        <label className="db-revision-recipient" title="원본을 유지하고 새 시안을 요청합니다.">
          <strong>시안 ${draft} → 새 시안</strong>
          <select aria-label="받는 Keeper" title=${recipient?.name} required value=${recipient?.name ?? ''}
            onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
              if (request.peek() !== state || !reachable.some(one => one.name === currentTarget.value)) return
              request.value = {
                ...blank,
                text: state.text,
                changed: state.changed,
                include: state.include,
                recipient: currentTarget.value,
                critic: state.critic === currentTarget.value ? null : state.critic,
              }
            }}>
            <option value="" disabled>받는 Keeper 선택</option>
            ${candidates.map(name => html`
              <option key=${name} value=${name} disabled=${!reachable.some(one => one.name === name)}>
                ${name === owner ? `${name} (작성자)` : name}
              </option>`)}
          </select>
        </label>
        ${(critics.length > 0 || missed !== null) && html`
          <label title="고치기 전과 고친 뒤에 시안을 보고 의견을 남깁니다.">
            의견을 줄 Keeper
            <select value=${critic ?? missed ?? ''}
              onChange=${({ currentTarget }: ChangeEvent<HTMLSelectElement>) => {
                request.value = { ...state, critic: currentTarget.value === '' ? null : currentTarget.value }
              }}>
              <option value="">의견 없이</option>
              ${missed !== null && !critics.some(({ name }) => name === missed) && html`<option value=${missed} disabled>${missed}</option>`}
              ${critics.map(({ name, paused }) => html`
                <option key=${name} value=${name} disabled=${paused}>${paused ? `${name} · 일시정지` : name}</option>`)}
            </select>
          </label>`}
      </div>
      ${missed !== null && html`
        <p role="alert">${missed}에게는 지금 의견을 부탁할 수 없습니다. 이대로 보내면 의견을 듣지 않고 고칩니다.</p>`}
      ${guest !== null && html`
        <p className="db-quiet" role="status">보내면 ${guest}도 이 디자인을 고칠 수 있습니다. 빼는 곳은 내력의 「고칠 수 있는 Keeper」입니다.</p>`}
      ${pins.map(pin => html`
        <label key=${pin.id}>
          <input type="checkbox" checked=${isTicked(state, pin)}
            onChange=${() => {
              request.value = { ...state, changed: state.changed.includes(pin.id)
                ? state.changed.filter(id => id !== pin.id) : [...state.changed, pin.id] }
            }} />
          <span>${pinLabel(pin)}</span>
        </label>`)}
      ${words.length > pins.length && html`<p role="status">아직 저장되지 않은 메모는 보내지 않습니다.</p>`}
      <textarea className="db-words" rows="2" aria-label="수정할 내용" placeholder="어떻게 바꿀까요?"
        value=${state.text}
        onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
          if (
            !isImeComposing(event)
            && !event.repeat
            && (event.metaKey || event.ctrlKey)
            && event.key === 'Enter'
            && ready
          ) {
            event.preventDefault()
            submitRevision()
          }
        }}
        onInput=${({ currentTarget }: ChangeEvent<HTMLTextAreaElement>) => {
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
      ${removed && html`<p role="alert">선택한 Keeper가 공유 목록에서 빠졌습니다. 받는 Keeper를 다시 선택해 주세요.</p>`}
      ${!removed && (reachable.length === 0 || (state.recipient !== null && !recipient)) && (roster.kind === 'loading'
        ? html`<p role="status">받을 Keeper를 확인하고 있습니다.</p>`
        : html`<p role="alert">${state.recipient ?? '이 디자인의 Keeper'}와 대화할 수 있는지 확인하지 못했습니다.</p>`)}
      <div className="db-reference-row">
        <button type="button" className="db-key" disabled=${!ready} onClick=${submitRevision}>수정 요청 보내기</button>
        ${recipient && conversation(recipient.name)}
      </div>`
  }
  return html`<div className="db-hand db-revision" role="group" aria-label="시안 수정 요청">${body()}</div>`
}
