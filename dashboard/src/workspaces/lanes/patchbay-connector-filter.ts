import { html } from '../../lib/html'
import { channelWriterLabels, isChannelWriter } from '../../lib/patchbay-channel-writers'
import { SLACK_GUEST_MEMORY_NOTICE } from '../../lib/slack-guest-access'
import { NO_CHANNEL_YET } from '../../patchbay/patchbay-channel-filter'
import type { PatchbayCable } from '../../patchbay/patchbay-model'
import { joinWriterFilter, parseWriterFilter, selectsGuests, writerDraft, writerFilterLabel } from '../../patchbay/patchbay-writer-filter'
import { SlackChannelPicker, SlackIdListInput } from './patchbay-channel-picker'
import { connectorReplies } from './patchbay-guest-path'
import type { SlackAppChannels } from './patchbay-slack-channels'
import './patchbay-connector-filter.css'

export interface ReplySettings {
  readonly keeper: string
  readonly cables: readonly PatchbayCable[]
  readonly inspect: (id: string) => void
  readonly inspectBotScope?: (keeper: string) => void
}

function ReplyLinks({ keeper, cables, inspect, inspectBotScope }: ReplySettings) {
  const replies = connectorReplies(cables, [keeper])
  const excludesGuests = replies.length > 0
    && replies.every(({ cable }) => selectsGuests(parseWriterFilter(cable.whenFilter)) === false)
  return html`
    <div className="pb-connector-filter pb-slack-mentions">
      ${excludesGuests
        ? html`<p className="pb-mention-error" role="status">이 패치에서 ${keeper}의 답장 케이블이 모두 손님을 제외합니다. 답장 설정에서 ‘초대받은 손님’을 선택하세요.</p>`
        : html`<p>답장 케이블에서 손님 포함 여부와 통과 조건, 검토자를 확인하세요.</p>`}
      ${replies.length === 0 ? html`<p>이 패치에는 ${keeper}의 답장 케이블이 없습니다.</p>` : html`
        <div>${replies.map(({ cable }) => html`
          <button type="button" key=${cable.id} className="pb-btn" onClick=${() => inspect(cable.id)}>
            답장 설정 열기 · ${cable.id} · ${writerFilterLabel(cable.whenFilter)}
          </button>
        `)}</div>
      `}
      ${inspectBotScope && html`
        <p>이 명단으로 부른 봇은 손님으로 답을 받습니다. ‘봇’ 승인 규칙은 Slack 봇 ID가 함께 저장된 글에 적용됩니다. ID가 없는 예전 글은 기존 출처로 확인하세요.</p>
        <div><button type="button" className="pb-btn" onClick=${() => inspectBotScope(keeper)}>
          저장된 봇 승인 범위 보기
        </button></div>
      `}
    </div>
  `
}

interface Props {
  readonly value: string
  readonly writers: readonly string[]
  readonly disabled: boolean
  readonly direction: 'message' | 'answer'
  readonly canListSlackGuests: boolean
  readonly channels: SlackAppChannels | undefined
  readonly replySettings?: ReplySettings
  readonly onChange: (value: string) => void
}

export function ConnectorFilter({ value, writers, disabled, onChange, direction, canListSlackGuests, channels, replySettings }: Props) {
  const allowMentions = canListSlackGuests && direction === 'message'
  const choices = [...new Set(writers.filter(isChannelWriter))]
  const { selection, filter, mentions, error, invalidMembers } = writerDraft(value)
  const guests = selectsGuests(filter) === true
  const selected = filter.kind === 'writer' ? filter.writers : []
  if (choices.length === 0 || filter.kind === 'unsupported' || selected.some((name) => !choices.includes(name))) {
    return html`<span className="pb-field" data-testid="pb-cable-writers">
      원문 작성자 · ${writerFilterLabel(value)} (현재 편집할 수 없음)
    </span>`
  }

  if (direction === 'answer' && mentions) {
    return html`
      <fieldset className="pb-connector-filter" disabled=${disabled || !canListSlackGuests}>
        <legend>답변의 원문 작성자 · ${writerFilterLabel(selection)}</legend>
        <p>이 연결은 답변을 보냅니다. 멘션 허용 목록은 메시지를 받는 연결에 지정하세요.</p>
        <button type="button" className="pb-btn" onClick=${() => onChange(selection)}>허용 목록 끄기</button>
      </fieldset>
    `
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
          : '기존 초대는 유지됩니다. 같은 워크스페이스의 지정한 멤버가 선택한 모든 채널에서 이 앱을 직접 부를 수 있습니다.'}</p>
        <p>이 목록으로 들어온 요청에는 도구 없이 답합니다. ${SLACK_GUEST_MEMORY_NOTICE}</p>
        ${mentions && html`
          <${SlackChannelPicker} purpose="guest" value=${mentions.channelFilter}
            channels=${channels} disabled=${disabled || !allowMentions}
            onChange=${(channelFilter: string) => onChange(joinWriterFilter(selection, { ...mentions, channelFilter }))} />
          <label>사람·봇의 Slack 멤버 ID
            <${SlackIdListInput} label="사람·봇의 Slack 멤버 ID" placeholder="U012ABC, U034DEF"
              value=${mentions.members} invalid=${invalidMembers}
              onChange=${(members: string) => onChange(joinWriterFilter(selection, { ...mentions, members }))} />
          </label>
          <p>Slack 프로필에서 멤버 ID(U 또는 W로 시작)를 복사하세요. 봇도 멤버 ID를 씁니다. 여러 명은 쉼표로 구분하세요.</p>
          ${error && html`<p className="pb-mention-error" role="status">${error}</p>`}
          <p>스레드마다 첫 봇 요청 한 건을 받습니다. 답장이 보류되면 사람이 직접 멘션하거나 봇이 새 스레드에서 요청하세요.</p>
          <p>채널 종류가 빠진 멘션은 봇의 공개 채널 조회(channels:read) 또는 비공개 채널 조회(groups:read) 권한으로 확인합니다.</p>
          <p>멤버나 채널을 바꾸면 이 목록으로 대기 중인 답장이 중단됩니다.</p>
        `}
      </fieldset>
      ${allowMentions && mentions && replySettings && html`<${ReplyLinks} ...${replySettings} />`}
    `}
  `
}
