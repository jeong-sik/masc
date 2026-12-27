import { Bookmark as BookmarkIcon, ChevronDown } from 'lucide-react'
import { AppearanceOptions, AppearancePicker, type PickerControls } from '../../components/appearance-picker'
import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { selectedChoice } from '../../lib/local-palettes'
import { PICTURE_IDS, PICTURE_NAMES, type PictureId } from '../../lib/picture-names'
import { contrastHidesArtwork, pictureChoice, userPrefs } from '../../lib/user-prefs'
import { chatPictureAddress, chatPictureOf, type ResolvedRoute } from '../../routes/router'
import type { ChatShortcuts } from './use-chat-landmark'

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

function Bookmark() {
  return html`<${BookmarkIcon} aria-hidden="true" size=${14} className="kp-chat-bookmark" />`
}

export function ChatPictureControls({ picture, shortcuts }: {
  readonly picture?: ChatPictureChoice
  readonly shortcuts: ChatShortcuts
}) {
  const { jump, describe } = shortcuts
  return html`
    ${picture && html`<${ChatPicturePicker} ...${picture} describe=${describe} />`}
    ${jump && html`
      <button type="button" className="btn-ghost kp-chat-jump"
        title=${resolveCopy({ ko: `${jump.label} 위치로 이동`, en: `Jump to ${jump.label}` })} onClick=${jump.go}
      ><${Bookmark} />${jump.label}</button>
    `}
  `
}

function ChatPicturePicker({ requested, onSelect, describe }: ChatPictureChoice & {
  readonly describe: ChatShortcuts['describe']
}) {
  const title = resolveCopy({ ko: '대화 그림', en: 'Chat picture' })
  const inherited = pictureChoice().selected
  const name = requested ? resolveCopy(PICTURE_NAMES[requested])
    : inherited ? resolveCopy({ ko: '전체', en: 'Auto' }) + ' · ' + resolveCopy(PICTURE_NAMES[inherited])
    : title

  const options = ({ selectedRef, onChoose }: PickerControls) => {
    const choose = (id: PictureId | null) => {
      if (requested !== id) onSelect(id)
      onChoose()
    }
    const hidden = contrastHidesArtwork.value
    const current = resolveCopy(selectedChoice(userPrefs.value).name)
    const check = html`<span className="dl-check" aria-hidden="true">✓</span>`
    return html`
      <${AppearanceOptions} label=${title}>
        <div className="kp-chat-pick-intro">
          <button type="button" data-theme-option="" className="up-theme-swatch"
            ref=${requested === null ? selectedRef : undefined} aria-pressed=${requested === null}
            onClick=${() => choose(null)}>
            <span className="up-swatch-label">
              ${resolveCopy({ ko: '전체 테마', en: 'Dashboard theme' })} · ${current}
              ${requested === null && check}
            </span>
          </button>
          <span><${Bookmark} /> ${resolveCopy({
            ko: '책갈피가 있으면 지금 대화에서 해당 기록으로 갈 수 있어요.',
            en: 'A bookmark means you can jump to that record in this chat.',
          })}</span>
        </div>
        ${hidden && html`<p role="status" className="ap-muted">${resolveCopy({
          ko: '고대비에서는 그림을 숨겨도 바로가기는 쓸 수 있어요.',
          en: 'High contrast hides the artwork. Shortcuts still work.',
        })}</p>`}
        <div className="dl-pictures">
          ${PICTURE_IDS.map(id => {
            const selected = requested === id
            const topic = describe(id)
            return html`
              <button key=${id} type="button" data-theme-option=${id} className="up-theme-swatch"
                ref=${selected ? selectedRef : undefined} aria-pressed=${selected} onClick=${() => choose(id)}>
                ${!hidden && html`<span className="kp-chat-sample" data-illustration=${id} aria-hidden="true" />`}
                <span className="up-swatch-label">${resolveCopy(PICTURE_NAMES[id])}${selected && check}</span>
                <span className="kp-chat-topic" data-available=${topic?.available}>
                  ${topic?.available && html`<${Bookmark} />`}
                  ${topic?.label ?? resolveCopy({ ko: '그림만 적용', en: 'Picture only' })}
                  ${topic && html`<span className="sr-only">${topic.available
                    ? resolveCopy({ ko: '바로가기 있음', en: 'Jump available' })
                    : resolveCopy({ ko: '표시한 기록 없음', en: 'No matching record shown' })}</span>`}
                </span>
              </button>
            `
          })}
        </div>
      <//>
    `
  }
  return html`
    <${AppearancePicker} className="btn-ghost kp-chat-picture" title=${title} options=${options}
      label=${requested || inherited ? title + ' · ' + name : title}>
      ${name}<${ChevronDown} aria-hidden="true" size=${14} />
    <//>
  `
}
