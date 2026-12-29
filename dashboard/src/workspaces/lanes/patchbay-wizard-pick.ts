/** Step 1 of the trigger wizard: the catalog, and a target to connect a trigger to at once. */

import { useRef, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { Search, Zap } from 'lucide-react'
import { html } from '../../lib/html'
import { focusNavigationControl, isDismissEscape } from '../../lib/keyboard'
import { needsWebhookKey, WEBHOOK_PROTOCOL_INFO } from '../runtime/addon-webhooks'
import {
  countWizardTriggers,
  filterWizardTriggers,
  WIZARD_CATEGORIES,
  type WizardCategory,
  type WizardTriggerChoice,
} from '../runtime/addon-trigger-choices'
import { groupLabel, type WizardGroupOption, type WizardTarget } from './patchbay-wizard-draft'
import { handleRadioGroupKeyDown, RadioChip, WizardSteps } from './patchbay-wizard-parts'

const KEEPERS_SHOWN = 8
const GROUPS_SHOWN = 4

/** The first `limit` of `all`, with the picked one among them. */
function shortList<T>(all: readonly T[], limit: number, isPicked: (item: T) => boolean): readonly T[] {
  const top = all.slice(0, limit)
  const picked = all.find(isPicked)
  return picked === undefined || top.includes(picked) ? top : [picked, ...top.slice(0, limit - 1)]
}

export interface WizardPickProps {
  readonly notice: string | null
  readonly search: string
  readonly onSearch: (search: string) => void
  readonly category: WizardCategory
  readonly onCategory: (category: WizardCategory) => void
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly target: WizardTarget
  readonly targetListed: boolean
  readonly onTarget: (target: WizardTarget) => void
  /** The trigger that is being connected from its card, and how far that is. */
  readonly connecting: { readonly choiceId: string; readonly stage: string } | null
  readonly canConnect: boolean
  readonly onChoose: (choice: WizardTriggerChoice) => void
  readonly onConnect: (choice: WizardTriggerChoice) => void
}

export function WizardPick(props: WizardPickProps) {
  const { search, target } = props
  const busy = props.connecting !== null
  const choices = filterWizardTriggers(search, props.category)
  const searchRef = useRef<HTMLInputElement>(null)
  return html`
    <div className="pb-wiz" data-testid="pb-trigger-wizard">
      <${WizardSteps} current=${1} />
      ${props.notice && html`<div className="pb-wiz-status-banner" data-tone="info" role="status">${props.notice}</div>`}
      <div className="pb-wiz-intro">
        <div className="pb-wiz-search-wrap">
          <${Search} size=${15} aria-hidden="true" />
          <input
            ref=${searchRef}
            type="search"
            enterKeyHint="search"
            className="pb-wiz-search"
            data-testid="pb-wiz-search"
            aria-label="트리거 검색"
            value=${search}
            placeholder="트리거 검색: GitHub, Slack, Discord, UDP, 포트노크, 주파수, 블루투스, MQTT, MIDI, 크론..."
            disabled=${busy}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => props.onSearch(e.currentTarget.value)}
            onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
              if (isDismissEscape(e) && search !== '') {
                e.preventDefault()
                e.stopPropagation()
                e.nativeEvent.stopPropagation()
                props.onSearch('')
              }
            }}
          />
        </div>
        <div
          className="pb-wiz-cats"
          role="tablist"
          aria-label="트리거 분류"
          onKeyDown=${(e: ReactKeyboardEvent) => focusNavigationControl(e, '[role="tab"]:not(:disabled)', 'horizontal', true)}
        >
          ${WIZARD_CATEGORIES.map((category) => {
            const active = props.category === category.id
            return html`
              <button
                key=${category.id}
                type="button"
                role="tab"
                aria-selected=${active}
                tabIndex=${active ? 0 : -1}
                className="pb-wh-tab"
                data-active=${active ? 'true' : 'false'}
                data-testid=${`pb-wiz-cat-${category.id}`}
                disabled=${busy}
                onClick=${() => props.onCategory(category.id)}
              >
                ${category.label} <small>${countWizardTriggers(category.id)}</small>
              </button>
            `
          })}
        </div>
      </div>

      ${!props.targetListed && target.kind !== 'none' && html`
        <div className="ap-error" role="alert" data-testid="pb-wiz-target-unavailable">
          선택한 대상(${target.kind === 'keeper' ? `@${target.name}` : target.id})이
          현재 목록에 없습니다. 대상이 나타날 때까지 기다리거나 다른 연결 대상을 선택하세요.
        </div>
      `}
      ${(!props.targetListed || props.keepers.length > 0 || props.groups.length > 0) && html`
        <${QuickTarget} ...${props} busy=${busy} />
      `}

      ${choices.length === 0
        ? (() => {
            const categoryFiltered = props.category !== 'all' && props.category !== 'popular'
            return html`
              <div className="pb-wh-empty">
                <span>
                  "${search}"에 맞는 트리거가 없습니다.${' '}
                  ${categoryFiltered
                    ? html`검색어를 지우거나 <strong>전체</strong> 탭을 눌러 보세요.`
                    : '검색어를 지워 보세요.'}
                </span>
                <div style=${{ marginTop: 'var(--sp-2)' }}>
                  <button
                    type="button"
                    className="pb-btn pb-btn--sm pb-btn--quiet"
                    data-testid="pb-wiz-reset-search"
                    onClick=${() => {
                      props.onSearch('')
                      if (categoryFiltered) props.onCategory('all')
                      searchRef.current?.focus()
                    }}
                  >
                    ${categoryFiltered ? '필터 초기화' : '검색어 지우기'}
                  </button>
                </div>
              </div>
            `
          })()
        : html`
            <div className="pb-wiz-grid">
              ${choices.map((choice) => html`<${TriggerCard} key=${choice.id} ...${props} choice=${choice} />`)}
            </div>
          `}
    </div>
  `
}

function QuickTarget(props: Pick<WizardPickProps, 'keepers' | 'groups' | 'target' | 'onTarget'> & { readonly busy: boolean }) {
  const { target, busy, onTarget } = props
  const isKeeper = (name: string) => target.kind === 'keeper' && target.name === name
  const isGroup = (group: WizardGroupOption) => target.kind === 'group' && target.id === group.id
  const shownKeepers = shortList(props.keepers, KEEPERS_SHOWN, isKeeper)
  const shownGroups = shortList(props.groups, GROUPS_SHOWN, isGroup)
  const selectedVisible =
    target.kind === 'none'
    || (target.kind === 'keeper' && shownKeepers.includes(target.name))
    || (target.kind === 'group' && shownGroups.some((group) => group.id === target.id))
  return html`
    <div className="pb-wiz-quick-target" data-testid="pb-wiz-quick-target">
      <span className="pb-wiz-label">바로 연결할 대상</span>
      <div className="pb-wiz-chips" role="radiogroup" aria-label="바로 연결 대상 선택" onKeyDown=${handleRadioGroupKeyDown}>
        ${shownKeepers.map((name) => html`
          <${RadioChip}
            key=${`quick-keeper:${name}`}
            active=${isKeeper(name)}
            testId=${`pb-wiz-quick-target-keeper-${name}`}
            disabled=${busy}
            onPick=${() => onTarget({ kind: 'keeper', name })}
          >Keeper @${name}<//>
        `)}
        ${shownGroups.map((group) => html`
          <${RadioChip}
            key=${`quick-group:${group.id}`}
            active=${isGroup(group)}
            testId=${`pb-wiz-quick-target-group-${group.id}`}
            disabled=${busy}
            onPick=${() => onTarget({ kind: 'group', id: group.id })}
          >그룹 · ${groupLabel(group)}<//>
        `)}
        <${RadioChip}
          active=${target.kind === 'none'}
          tabbable=${target.kind === 'none' || !selectedVisible}
          testId="pb-wiz-quick-target-none"
          disabled=${busy}
          onPick=${() => onTarget({ kind: 'none' })}
        >나중에 연결<//>
      </div>
    </div>
  `
}

function targetName(target: WizardTarget, groups: readonly WizardGroupOption[]): string | null {
  switch (target.kind) {
    case 'none': return null
    case 'keeper': return `@${target.name}`
    case 'group': {
      const group = groups.find((g) => g.id === target.id)
      return group === undefined ? target.id : groupLabel(group)
    }
  }
}

function connectLabel(choice: WizardTriggerChoice, target: string | null): string {
  if (target === null) return '수신 주소 만들기'
  const action = needsWebhookKey(WEBHOOK_PROTOCOL_INFO[choice.defaultProtocol].keyMode) ? '수신 주소 만들기' : '바로 연결'
  return `${action} (${target})`
}

function TriggerCard(props: WizardPickProps & { readonly choice: WizardTriggerChoice }) {
  const { choice, connecting } = props
  const busy = connecting !== null
  const sendsOnly = choice.defaultDirection === 'outbound' && !choice.bidirectional
  const label = connectLabel(choice, targetName(props.target, props.groups))
  return html`
    <div className="pb-wiz-card-shell">
      <button
        type="button"
        className="pb-wiz-card"
        data-testid=${`pb-wiz-choice-${choice.id}`}
        disabled=${busy}
        onClick=${() => props.onChoose(choice)}
      >
        <div className="pb-wiz-card-top">
          <span className="pb-wh-proto-tag">${choice.category === 'http_webhook' ? 'HTTP 웹훅' : choice.category}</span>
          <span className="pb-wh-badge" data-tone=${sendsOnly ? 'warn' : 'ok'}>
            ${choice.bidirectional ? '수신 · 발신' : sendsOnly ? '발신' : '수신'}
          </span>
        </div>
        <strong className="pb-wiz-card-title">${choice.label}</strong>
        <p className="pb-wiz-card-desc">${choice.summary}</p>
      </button>
      ${choice.source === 'webhook' && choice.defaultDirection === 'inbound' && html`
        <div className="pb-wiz-card-foot">
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--primary pb-wiz-quick-btn"
            data-testid=${`pb-wiz-quick-${choice.id}`}
            aria-label=${`${choice.shortLabel} ${label}`}
            disabled=${busy || !props.canConnect}
            onClick=${() => props.onConnect(choice)}
          >
            <${Zap} size=${13} aria-hidden="true" />
            ${connecting?.choiceId === choice.id ? connecting.stage : label}
          </button>
        </div>
      `}
    </div>
  `
}
