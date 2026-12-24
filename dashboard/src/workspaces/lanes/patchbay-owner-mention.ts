import { html } from '../../lib/html'
import { CHANNEL_FILTER_PREFIX, EVERY_CHANNEL, isChannelFilter, parseChannelFilter } from './patchbay-channel-filter'
import './patchbay-connector-filter.css'

interface Props {
  readonly value: string
  readonly disabled: boolean
  readonly onChange: (value: string) => void
}

export function OwnerMentionChannels({ value, disabled, onChange }: Props) {
  const filter = parseChannelFilter(value)
  const every = filter.kind === 'every'
  const typed = every || !isChannelFilter(value) ? '' : value.trim().slice(CHANNEL_FILTER_PREFIX.length)
  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-channels" disabled=${disabled}>
      <legend>주인을 부른 글을 받을 채널</legend>
      <div>
        <button type="button" className="pb-seg-item" aria-pressed=${every}
          onClick=${() => onChange(EVERY_CHANNEL)}>모든 채널</button>
        <input type="text" className="pb-dsl-select" aria-label="채널 ID" placeholder="C0123456789, C9876543210"
          title="Slack 채널 세부정보 맨 아래에 채널 ID가 있습니다. 여러 개는 쉼표로 나눕니다."
          aria-invalid=${filter.kind === 'unreadable'}
          value=${typed}
          onChange=${(event: { currentTarget: HTMLInputElement }) =>
            onChange(`${CHANNEL_FILTER_PREFIX}${event.currentTarget.value.replace(/\s+/g, '').toUpperCase()}`)} />
      </div>
    </fieldset>
  `
}
