import type { ChangeEvent } from 'react'
import { keeperPath } from '../../routes/paths'
import { chatPictureAddress, chatPictureOf, type ResolvedRoute } from '../../routes/router'
import type { ChatJump } from './use-chat-landmark'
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
  // A conversation can also be shown beside its roster at /keepers. Give
  // the link the exact Keeper, even if the roster later changes order.
  return {
    requested: chatPictureOf(query),
    onSelect: id => navigate(chatPictureAddress({ path: keeperPath(keeper, 'chat'), query }, id)),
  }
}

export function ChatPictureControls({ picture, jump, describe }: {
  readonly picture?: ChatPictureChoice
  readonly jump?: ChatJump | null
  readonly describe: (id: PictureId) => string | undefined
}) {
  return html`
    ${picture && html`<${ChatPictureSelect} ...${picture} hasJump=${!!jump} describe=${describe} />`}
    ${jump && html`
      <button type="button" className="btn-ghost kp-chat-jump"
        title=${`${jump.label} 위치로 이동`} onClick=${jump.go}
      >${jump.label}<span aria-hidden="true"> ↧</span></button>
    `}
  `
}

function ChatPictureSelect({ requested, onSelect, hasJump, describe }: ChatPictureChoice & {
  readonly hasJump: boolean
  readonly describe: (id: PictureId) => string | undefined
}) {
  return html`
    <select
      className="kp-chat-picture"
      aria-label="대화 그림"
      title="이 대화에만 적용"
      value=${requested ?? ''}
      onChange=${(event: ChangeEvent<HTMLSelectElement>) => onSelect(pictureId(event.currentTarget.value))}
    >
      <option value="">전체 테마</option>
      ${PICTURE_IDS.map(id => {
        const name = resolveCopy(PICTURE_NAMES[id])
        const topic = id === requested && hasJump ? undefined : describe(id)
        return html`<option key=${id} value=${id}>${topic ? name + ' · ' + topic : name}</option>`
      })}
    </select>
  `
}
