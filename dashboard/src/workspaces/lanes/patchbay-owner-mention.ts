import { html } from '../../lib/html'
import {
  CHANNEL_FILTER_PREFIX, channelFilterLabel, channelText, chosenChannels, EVERY_CHANNEL, parseChannelFilter,
  toggleChannel, typedChannels,
} from './patchbay-channel-filter'
import type { SlackAppChannels } from './patchbay-slack-channels'
import './patchbay-connector-filter.css'

interface Props {
  readonly value: string
  readonly disabled: boolean
  /** The channels the Keeper's app is in. Undefined while they are not read, and for a reader who is not the operator. */
  readonly channels: SlackAppChannels | undefined
  readonly onChange: (value: string) => void
}

export function OwnerMentionChannels({ value, disabled, channels, onChange }: Props) {
  const known = channels?.kind === 'ready' ? channels.channels : []
  const names = new Map(known.map(({ id, name }) => [id, name]))
  if (disabled) {
    return html`
      <div className="pb-connector-filter" data-testid="pb-cable-channels">
        주인을 부른 글을 받을 채널 <strong>${channelFilterLabel(value, names)}</strong>
      </div>
    `
  }
  const filter = parseChannelFilter(value)
  const chosen = chosenChannels(value)
  // A chosen channel the app's list does not hold is listed by its id, so it can still be taken out.
  const listed = [...known.map(({ id }) => id), ...chosen.filter((id) => !names.has(id))]
  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-channels">
      <legend>주인을 부른 글을 받을 채널</legend>
      <div>
        <button type="button" className="pb-seg-item" aria-pressed=${filter.kind === 'every'}
          onClick=${() => onChange(EVERY_CHANNEL)}>모든 채널</button>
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
            onChange(`${CHANNEL_FILTER_PREFIX}${event.currentTarget.value.replace(/\s+/g, '').toUpperCase()}`)} />
      </div>
      ${channels?.kind === 'failed' && html`<p role="status">채널 이름을 읽지 못했습니다. ID로 적어 주세요.</p>`}
    </fieldset>
  `
}
