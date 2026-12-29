import { useId, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { SLACK_ID_LIMIT } from '../../lib/slack-identifier'
import {
  CHANNEL_FILTER_PREFIX, channelFilterLabel, channelSelectionError, channelText, chosenChannels, EVERY_CHANNEL, parseChannelFilter,
  normalizeSlackIdList, toggleChannel, typedChannels,
} from '../../patchbay/patchbay-channel-filter'
import type { SlackAppChannels } from './patchbay-slack-channels'
import './patchbay-connector-filter.css'

interface IdListProps {
  readonly value: string
  readonly label: string
  readonly placeholder: string
  readonly invalid: boolean
  readonly onChange: (value: string) => void
}

/** The cable owns the normalized selection. Preserve text and caret while
 *  typing. A multiline paste keeps its line break, so two IDs cannot silently
 *  become a single one. */
export function SlackIdListInput({ value, label, placeholder, invalid, onChange }: IdListProps) {
  const [editing, setEditing] = useState<string | null>(null)
  const text = editing !== null && normalizeSlackIdList(editing) === value ? editing : value
  return html`
    <textarea rows="1" className="pb-dsl-select" aria-label=${label} placeholder=${placeholder}
      autoComplete="off" spellCheck=${false} aria-invalid=${invalid} value=${text}
      onBlur=${() => setEditing(null)}
      onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => {
        const raw = event.currentTarget.value
        setEditing(raw)
        onChange(normalizeSlackIdList(raw))
      }} />
  `
}

interface Props {
  readonly purpose?: 'owner' | 'guest'
  readonly value: string
  readonly disabled: boolean
  /** The channels the Keeper's app is in. Undefined while they are not read, and for a reader who is not the operator. */
  readonly channels: SlackAppChannels | undefined
  readonly onChange: (value: string) => void
}

export function SlackChannelPicker({ value, disabled, channels, onChange, purpose = 'owner' }: Props) {
  const errorId = useId()
  const label = purpose === 'owner' ? '주인을 부른 글을 받을 채널' : '직접 멘션을 허용할 채널'
  const known = channels?.kind === 'ready' ? channels.channels : []
  const names = new Map(known.map(({ id, name }) => [id, name]))
  const filter = parseChannelFilter(value)
  const chosen = filter.kind === 'these' ? new Set(filter.channels) : chosenChannels(value)
  const unlisted = [...chosen].filter((id) => !names.has(id))
  // Only a completed read can tell us an ID is absent. The list cannot
  // tell us why, and a manually entered ID is still a valid selection.
  const notice = channels?.kind === 'ready' && filter.kind === 'these' && unlisted.length > 0
    ? html`<p role="status">이 앱의 목록에 없는 채널 ${unlisted.length}개를 ID로 표시합니다. 채널 ID와 앱 참여 여부를 확인하세요.</p>`
    : null
  if (disabled) {
    return html`
      <div className="pb-connector-filter" data-testid="pb-cable-channels">
        ${label} <strong>${channelFilterLabel(value, names)}</strong>
        ${notice}
      </div>
    `
  }
  // A chosen channel the app's list does not hold is listed by its id, so it can still be taken out.
  const listed = [...known.map(({ id }) => id), ...unlisted]
  // Guest channel errors are already presented with the member list.
  const ownerError = purpose === 'owner' ? channelSelectionError(value, purpose) : null
  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-channels" aria-describedby=${ownerError ? errorId : undefined}>
      <legend>${label}</legend>
      <div>
        ${purpose === 'owner' && html`<button type="button" className="pb-seg-item" aria-pressed=${filter.kind === 'every'}
          onClick=${() => onChange(EVERY_CHANNEL)}>모든 채널</button>`}
        ${listed.length > 0 && html`
          <div className="pb-channel-choices" role="group" aria-label="채널">
            ${listed.map((id) => html`
              <button key=${id} type="button" className="pb-seg-item" title=${id} aria-pressed=${chosen.has(id)}
                onClick=${() => onChange(toggleChannel(value, id))}>${channelText(id, names)}</button>
            `)}
          </div>
        `}
        <${SlackIdListInput} label="채널 ID" placeholder="C0123456789, C9876543210"
          invalid=${filter.kind === 'unreadable'} value=${typedChannels(value)}
          onChange=${(text: string) => onChange(`${CHANNEL_FILTER_PREFIX}${text}`)} />
      </div>
      ${ownerError && html`<p id=${errorId}>${ownerError}</p>`}
      ${channels?.kind === 'failed' && html`<p role="status">채널 이름을 읽지 못했습니다. ID로 적어 주세요.</p>`}
      <p>채널 ID는 Slack 채널 세부정보 맨 아래에 있습니다. ID 하나당 최대 ${SLACK_ID_LIMIT}자이며 여러 개는 쉼표로 구분하세요.</p>
      ${notice}
    </fieldset>
  `
}
