import type { ChangeEvent } from 'react'
import { chatPictureAddress, chatPictureOf, type ResolvedRoute } from '../../routes/router'
import { chatInterest } from './chat-landmarks'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { PICTURE_IDS, PICTURE_NAMES, pictureId, type PictureId } from '../../lib/picture-names'

export interface ChatPictureChoice {
  readonly requested: PictureId | null
  readonly onSelect: (id: PictureId | null) => void
}

export function chatPictureChoice(
  keeper: string, query: ResolvedRoute['query'], navigate: (address: string) => void,
): ChatPictureChoice {
  return {
    requested: chatPictureOf(query),
    onSelect: id => navigate(chatPictureAddress(keeper, query, id)),
  }
}

export function ChatPictureSelect({ requested, onSelect, hasJump }: ChatPictureChoice & { readonly hasJump: boolean }) {
  return html`
    <select
      className="kp-chat-picture"
      aria-label="대화 그림"
      title="이 Keeper의 대화에 적용"
      value=${requested ?? ''}
      onChange=${(event: ChangeEvent<HTMLSelectElement>) => onSelect(pictureId(event.currentTarget.value))}
    >
      <option value="">전체 테마</option>
      ${PICTURE_IDS.map(id => {
        const name = resolveCopy(PICTURE_NAMES[id])
        return html`<option key=${id} value=${id}>${id === requested && hasJump ? name : name + ' · ' + chatInterest(id)}</option>`
      })}
    </select>
  `
}
