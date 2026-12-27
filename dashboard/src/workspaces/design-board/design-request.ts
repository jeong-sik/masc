/** Both kinds of design requests travel as ordinary Keeper messages. A reply
 *  lost after admission must be retried with the same recipient and operation. */
import type { Signal } from '@preact/signals-react'
import { useEffect } from 'react'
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

export interface Writing {
  readonly kind: 'writing'
  readonly error?: string
}

interface Letter {
  readonly keeper: string
  readonly message: string
  readonly operationId: string
  readonly attachments: readonly AttachmentRef[]
}

type Delivery<T extends Writing> =
  | { readonly kind: 'sending'; readonly keeper: string }
  | { readonly kind: 'unconfirmed'; readonly letter: Letter; readonly original: T }
  | { readonly kind: 'accepted'; readonly keeper: string }

export type RequestState<T extends Writing> = T | Delivery<T>

export function useRecipients() {
  useEffect(() => { void loadKeeperRosterSource('listing', 'mount') }, [])
  const { roster } = readKeeperRosterSources()
  const session = authSession.value
  const people = roster.kind === 'value' ? roster.data.rows.filter(k => canAccessKeeperChat(k.ownership, session)) : []
  /** Instead of somebody to choose. */
  const nobody = roster.kind === 'loading' ? html`<p role="status">Keeper를 읽고 있습니다.</p>`
    : people.length > 0 ? null
    : html`
      <p role="alert">${roster.kind === 'value' ? '대화할 수 있는 Keeper가 없습니다.' : 'Keeper 목록을 읽지 못했습니다.'}
        <button type="button" onClick=${() => { void loadKeeperRosterSource('listing', 'manual') }}>Keeper 다시 읽기</button>
      </p>`
  return { roster, people, nobody }
}

async function deliver<T extends Writing>(request: Signal<RequestState<T>>, original: T, letter: Letter, epoch: number) {
  const response = await enqueueKeeperChat({ ...letter, mode: { kind: 'queue' } })
  if (!isEpochCurrent(epoch)) return
  if (response.accepted) {
    const { detail } = acceptedReplyState(response.state)
    request.value = detail === null ? { kind: 'accepted', keeper: letter.keeper } : { ...original, error: detail }
    notifySubmission(letter.keeper, ['queue', 'waiting'])
  } else if (response.rejected) {
    request.value = { ...original, error: `서버가 요청을 받지 않았습니다. ${response.error}` }
  } else {
    request.value = { kind: 'unconfirmed', letter, original }
  }
}

/** `before` is done first, and says why it was not. The letter stays here then. */
export async function send<T extends Writing>(
  request: Signal<RequestState<T>>, original: T, keeper: string, message: string, file?: File,
  before?: () => Promise<string | undefined>,
) {
  if (request.peek() !== original) return
  const epoch = currentSessionEpoch()
  request.value = { kind: 'sending', keeper }
  if (before) {
    const trouble = await before()
    if (!isEpochCurrent(epoch)) return
    if (trouble !== undefined) {
      request.value = { ...original, error: trouble }
      return
    }
  }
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

export const conversation = (keeper: string) =>
  html`<a className="db-key db-soft" href=${`#${keeperPath(keeper, 'chat')}`}>대화 보기</a>`

export function receipt<T extends Writing>(
  request: Signal<RequestState<T>>, state: Delivery<T>, blank: T, people: readonly { readonly name: string }[],
) {
  if (state.kind === 'sending') return html`<p role="status">${state.keeper}에게 요청을 보내고 있습니다.</p>`
  const keeper = state.kind === 'accepted' ? state.keeper : state.letter.keeper
  const available = people.some(p => p.name === keeper)
  return html`
    ${state.kind === 'accepted'
      ? html`<p role="status">${keeper}에게 보낼 요청을 서버가 접수했습니다. 시안은 Keeper가 올리면 보드에 나타납니다.</p>`
      : html`<p role="alert">${keeper}에게 보낸 요청의 접수 여부를 확인하지 못했습니다. 새 요청을 써도 이전 요청은 취소되지 않습니다.</p>`}
    <div className="db-reference-row">
      ${state.kind === 'unconfirmed' && html`
        <button type="button" className="db-key" disabled=${!available} onClick=${() => {
          if (!available || request.peek() !== state) return
          request.value = { kind: 'sending', keeper }
          void deliver(request, state.original, state.letter, currentSessionEpoch())
        }}>같은 요청 다시 보내기</button>`}
      ${available && conversation(keeper)}
      <button type="button" className="db-key db-soft" onClick=${() => { request.value = blank }}>새 요청 쓰기</button>
    </div>`
}
