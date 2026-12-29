import { html } from '../../lib/html'
import {
  CHANNEL_FILTER_PREFIX, channelFilterLabel, channelText, chosenChannels, EVERY_CHANNEL, parseChannelFilter,
  normalizeSlackIdList, toggleChannel, typedChannels,
} from '../../patchbay/patchbay-channel-filter'
import type { SlackAppChannels } from './patchbay-slack-channels'
import './patchbay-connector-filter.css'

interface Props {
  readonly purpose?: 'owner' | 'guest'
  readonly value: string
  readonly disabled: boolean
  /** The channels the Keeper's app is in. Undefined while they are not read, and for a reader who is not the operator. */
  readonly channels: SlackAppChannels | undefined
  readonly onChange: (value: string) => void
}

export function SlackChannelPicker({ value, disabled, channels, onChange, purpose = 'owner' }: Props) {
  const label = purpose === 'owner' ? '주인을 부른 글을 받을 채널' : '직접 멘션을 허용할 채널'
  const known = channels?.kind === 'ready' ? channels.channels : []
  const names = new Map(known.map(({ id, name }) => [id, name]))
  const filter = parseChannelFilter(value)
  const chosen = chosenChannels(value)
  const unlisted = chosen.filter((id) => !names.has(id))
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
  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-channels">
      <legend>${label}</legend>
      <div>
        ${purpose === 'owner' && html`<button type="button" className="pb-seg-item" aria-pressed=${filter.kind === 'every'}
          onClick=${() => onChange(EVERY_CHANNEL)}>모든 채널</button>`}
        ${listed.length > 0 && html`
          <div className="pb-channel-choices" role="group" aria-label="채널">
            ${listed.map((id) => html`
              <button key=${id} type="button" className="pb-seg-item" title=${id} aria-pressed=${chosen.includes(id)}
                onClick=${() => onChange(toggleChannel(value, id))}>${channelText(id, names)}</button>
            `)}
          </div>
        `}
        <input type="text" className="pb-dsl-select" aria-label="채널 ID" placeholder="C0123456789, C9876543210"
          title="목록에 없는 채널은 ID로 적습니다. Slack 채널 세부정보 맨 아래에 있습니다. 여러 개는 쉼표로 나눕니다."
          aria-invalid=${filter.kind === 'unreadable'}
          value=${typedChannels(value)}
          onChange=${(event: { currentTarget: HTMLInputElement }) =>
            onChange(`${CHANNEL_FILTER_PREFIX}${normalizeSlackIdList(event.currentTarget.value)}`)} />
      </div>
      ${channels?.kind === 'failed' && html`<p role="status">채널 이름을 읽지 못했습니다. ID로 적어 주세요.</p>`}
      ${notice}
    </fieldset>
  `
}
