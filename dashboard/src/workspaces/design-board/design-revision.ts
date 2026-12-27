/** A request to change a drawing is an ordinary message, separate from the answer to a round. */

import { signal, type Signal } from '@preact/signals-react'
import { useEffect, type ChangeEvent } from 'react'
import { uploadAttachment, type AttachmentRef } from '../../api/attachments'
import { resolveAttachmentMimeType } from '../../components/attachments/validation'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { randomUuid } from '../../lib/uuid'
import { keeperPath } from '../../routes/paths'
import { notifySubmission } from '../keepers/chat-pending-submissions'
import { acceptedReplyState } from '../keepers/chat-stream-notices'
import { enqueueKeeperChat } from '../keepers/chat-submit'
import { canAccessKeeperChat } from '../keepers/keeper-access'
import { loadKeeperRosterSource, readKeeperRosterSources } from '../keepers/keeper-roster-read'
import type { Pin } from './design-answers'
import type { Board } from './design-board'
import type { Reference } from './design-reference'
import type { Design } from './design-store'

interface Writing {
  readonly kind: 'writing'
  readonly text: string
  readonly omitted: readonly number[]
  readonly include: Reference | null
  readonly error?: string
}

interface Letter {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly attachments: readonly AttachmentRef[]
}

type RequestState = Writing
  | { readonly kind: 'sending' }
  | { readonly kind: 'unconfirmed'; readonly letter: Letter; readonly original: Writing }
  | { readonly kind: 'accepted' }

const blank: Writing = { kind: 'writing', text: '', omitted: [], include: null }
// Changing the comparison or revisiting this drawing must not lose an outstanding request's identity.
const requests = new WeakMap<Board, Map<string, Signal<RequestState>>>()

function requestOf(board: Board, { owner, design }: Design, draft: number): Signal<RequestState> {
  const here = requests.get(board) ?? new Map<string, Signal<RequestState>>()
  requests.set(board, here)
  const key = JSON.stringify([owner, design, draft])
  const request = here.get(key) ?? signal<RequestState>(blank)
  here.set(key, request)
  return request
}

function messageOf(design: string, draft: number, pins: readonly Pin[], words: string, include: Reference | null) {
  return [
    `Design Studio의 ${design}/${draft}에서 출발해 새 시안을 만들어 주세요.`,
    '원본과 수정안을 보드에 함께 올려 제가 고르게 해 주세요. 내보내거나 프로젝트 코드를 바꾸지 마세요.',
    ...pins.map(pin => `• ${pin.frame} 화면 (${pin.x}, ${pin.y})에 남긴 메모 — ${pin.say}`),
    words.trim(),
    include?.link ? `참고할 원본 — ${include.link.href}` : '',
    include?.image ? '첨부한 화면도 참고해 주세요.' : '',
  ].filter(Boolean).join('\n')
}

async function deliver(request: Signal<RequestState>, original: Writing, letter: Letter, epoch: number) {
  const response = await enqueueKeeperChat({ ...letter, mode: { kind: 'queue' } })
  if (!isEpochCurrent(epoch)) return
  if (response.accepted) {
    const { detail } = acceptedReplyState(response.state)
    request.value = detail === null ? { kind: 'accepted' } : { ...original, error: detail }
    notifySubmission(letter.keeper, ['queue', 'waiting'])
  } else if (response.rejected) {
    request.value = { ...original, error: `서버가 요청을 받지 않았습니다. ${response.error}` }
  } else {
    request.value = { kind: 'unconfirmed', letter, original }
  }
}

async function send(request: Signal<RequestState>, original: Writing, keeper: string, message: string, file?: File) {
  if (request.peek() !== original) return
  const epoch = currentSessionEpoch()
  request.value = { kind: 'sending' }
  const attachments: AttachmentRef[] = []
  if (file) {
    const uploaded = await uploadAttachment(file, { mimeType: resolveAttachmentMimeType(file) })
    if (!isEpochCurrent(epoch)) return
    if (!uploaded.ok) {
      request.value = { ...original, error: `첨부하지 못해 요청을 보내지 않았습니다. ${uploaded.error.message}` }
      return
    }
    attachments.push(uploaded.value)
  }
  await deliver(request, original, { keeper, message, attachments, operationId: `op-${randomUuid()}` }, epoch)
}

export function RevisionRequest({ board, design, draft, reference }: {
  board: Board; design: Design; draft: number; reference: Reference | null
}) {
  const { owner } = design
  const request = requestOf(board, design, draft)
  const state = request.value
  useEffect(() => { void loadKeeperRosterSource('listing', 'mount') }, [])
  const { roster } = readKeeperRosterSources()
  const keeper = roster.kind === 'value' ? roster.data.rows.find(one => one.name === owner) : undefined
  const available = keeper && canAccessKeeperChat(keeper.ownership, authSession.value)
  const chat = available && html`<a className="db-key db-soft" href=${`#${keeperPath(owner, 'chat')}`}>대화 보기</a>`

  const body = () => {
    switch (state.kind) {
      case 'sending': return html`<p role="status">${owner}에게 요청을 보내고 있습니다.</p>`
      case 'accepted': return html`
        <p role="status">${owner}에게 보낼 수정 요청을 서버가 접수했습니다.</p>
        <div className="db-reference-row">
          ${chat}
          <button type="button" className="db-key db-soft" onClick=${() => { request.value = blank }}>새 요청 쓰기</button>
        </div>`
      case 'unconfirmed': return html`
        <p role="alert">접수 여부를 확인하지 못했습니다. 새 요청을 써도 이전 요청은 취소되지 않습니다.</p>
        <div className="db-reference-row">
          <button type="button" className="db-key" disabled=${!available} onClick=${() => {
            if (request.peek() !== state) return
            request.value = { kind: 'sending' }
            void deliver(request, state.original, state.letter, currentSessionEpoch())
          }}>같은 요청 다시 보내기</button>
          ${chat}
          <button type="button" className="db-key db-soft" onClick=${() => { request.value = blank }}>새 요청 쓰기</button>
        </div>`
      case 'writing': {
        const words = board.pins.of(design.design).filter(one => one.draft === draft)
        const pins = words.flatMap(({ way }) => way.kind === 'kept' ? [way.pin] : [])
        const selected = pins.filter(pin => !state.omitted.includes(pin.id))
        const include = reference === state.include ? reference : null
        const ready = available && (selected.length > 0 || state.text.trim() !== '')
        return html`
          <strong>시안 ${draft} · ${owner}에게 수정 요청</strong>
          <p>원본과 수정안을 보드에서 다시 고르게 해 달라고 요청합니다.</p>
          ${pins.map(pin => html`
            <label key=${pin.id}>
              <input type="checkbox" checked=${!state.omitted.includes(pin.id)}
                onChange=${({ currentTarget }: ChangeEvent<HTMLInputElement>) => {
                  request.value = { ...state, omitted: currentTarget.checked
                    ? state.omitted.filter(id => id !== pin.id) : [...state.omitted, pin.id] }
                }} />
              <span>${pin.frame} · ${pin.say}</span>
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
          ${!available && (roster.kind === 'loading'
            ? html`<p role="status">받을 Keeper를 확인하고 있습니다.</p>`
            : html`<p role="alert">${owner}와 대화할 수 있는지 확인하지 못했습니다.</p>`)}
          <div className="db-reference-row">
            <button type="button" className="db-key" disabled=${!ready} onClick=${() => {
              if (!ready) return
              const message = messageOf(design.design, draft, selected, state.text, include)
              void send(request, state, owner, message, include?.image?.file)
            }}>수정 요청 보내기</button>
            ${chat}
          </div>`
      }
    }
  }
  return html`<div className="db-hand db-revision" role="group" aria-label="시안 수정 요청">${body()}</div>`
}
