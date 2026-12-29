import { html } from '../../lib/html'
import { channelWriterLabels, isChannelWriter } from '../../lib/patchbay-channel-writers'
import { NO_CHANNEL_YET } from '../../patchbay/patchbay-channel-filter'
import { joinWriterFilter, writerDraft, writerFilterLabel } from '../../patchbay/patchbay-writer-filter'
import { SlackChannelPicker } from './patchbay-channel-picker'
import type { SlackAppChannels } from './patchbay-slack-channels'
import './patchbay-connector-filter.css'

interface Props {
  readonly value: string
  readonly writers: readonly string[]
  readonly disabled: boolean
  readonly allowMentions: boolean
  readonly channels: SlackAppChannels | undefined
  readonly onChange: (value: string) => void
}

export function ConnectorFilter({ value, writers, disabled, onChange, allowMentions, channels }: Props) {
  const choices = [...new Set(writers.filter(isChannelWriter))]
  const { selection, filter, mentions, error } = writerDraft(value)
  const guests = filter.kind === 'any' || (filter.kind === 'writer' && filter.writers.includes('guest'))
  const selected = filter.kind === 'writer' ? filter.writers : []
  if (choices.length === 0 || filter.kind === 'unsupported' || selected.some((name) => !choices.includes(name))) {
    return html`<span className="pb-field" data-testid="pb-cable-writers">
      원문 작성자 · ${writerFilterLabel(value)} (현재 편집할 수 없음)
    </span>`
  }

  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-writers" disabled=${disabled}>
      <legend>원문 작성자 · 하나라도 일치</legend>
      <div>
        <button type="button" className="pb-seg-item" aria-pressed=${filter.kind === 'any'}
          onClick=${() => onChange(joinWriterFilter('any', mentions))}>모든 작성자</button>
        ${choices.map((writer) => {
          const checked = selected.includes(writer)
          return html`
            <label key=${writer}>
              <input type="checkbox" checked=${checked}
                disabled=${(checked && selected.length === 1) || (mentions !== null && writer === 'guest')}
                onChange=${() => {
                  const next = choices.filter((name) => (mentions !== null && name === 'guest')
                    || (name === writer ? !checked : selected.includes(name)))
                  if (next.length > 0) onChange(joinWriterFilter(`writer:${next.join(',')}`, mentions))
                }} />
              ${channelWriterLabels[writer]}
            </label>
          `
        })}
      </div>
    </fieldset>
    ${(allowMentions || mentions !== null) && html`
      <fieldset className="pb-connector-filter pb-slack-mentions" data-testid="pb-slack-mentions"
        disabled=${disabled || !allowMentions}>
        <legend>Slack 멘션 허용 목록</legend>
        <div>
          <button type="button" className="pb-seg-item" aria-pressed=${mentions !== null}
            disabled=${!guests && mentions === null}
            onClick=${() => onChange(joinWriterFilter(selection, mentions ? null : { channelFilter: NO_CHANNEL_YET, members: '' }))}>
            ${mentions ? '허용 목록 끄기' : '채널과 멤버 지정'}
          </button>
        </div>
        <p>${!guests ? '먼저 작성자 조건에 손님을 포함하세요.'
          : '기존 초대는 유지됩니다. 같은 워크스페이스에서 아래 두 조건을 모두 충족하면 초대 없이도 이 앱을 직접 멘션할 수 있습니다.'}</p>
        ${mentions && html`
          <${SlackChannelPicker} purpose="guest" value=${mentions.channelFilter}
            channels=${channels} disabled=${disabled || !allowMentions}
            onChange=${(channelFilter: string) => onChange(joinWriterFilter(selection, { ...mentions, channelFilter }))} />
          <label>사람·봇의 Slack 멤버 ID
            <input type="text" className="pb-dsl-select" placeholder="U012ABC, U034DEF" autoComplete="off"
              value=${mentions.members}
              onChange=${(event: { currentTarget: HTMLInputElement }) => onChange(joinWriterFilter(selection, {
                ...mentions, members: event.currentTarget.value.replace(/\s+/g, '').toUpperCase(),
              }))} />
          </label>
          <p>Slack 프로필에서 멤버 ID를 복사하세요. 봇도 U로 시작하는 멤버 ID를 씁니다. 여러 명은 쉼표로 구분하세요.</p>
          ${error && html`<p className="pb-mention-error" role="status">${error}</p>`}
          <p>허용 목록으로 받은 요청에는 도구 없이 답합니다. 봇 요청은 한 스레드에서 첫 한 건만 받습니다.</p>
        `}
      </fieldset>
    `}
  `
}
