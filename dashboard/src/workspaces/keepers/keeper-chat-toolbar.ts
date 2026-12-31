import { useState } from 'react'
import { PopoverMenu } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { ChatPictureControls, type ChatPictureChoice } from './keeper-chat-picture'
import type { CompanionSideView } from './keeper-chat-side-panel'
import type { ChatShortcuts } from './use-chat-landmark'
import {
  internalModeLabel,
  nextInternalMode,
  nextThinkingMode,
  nextToolsMode,
  thinkingModeLabel,
  toolsModeLabel,
  type ChatBlockPrefs,
} from './chat-blocks'

function withCount(label: string, count: number): string {
  return count > 0 ? `${label} (${count})` : label
}

/** What the conversation shows, and what opens beside it. */
export function KeeperChatToolbar(props: {
  readonly picture?: ChatPictureChoice
  readonly shortcuts: ChatShortcuts
  readonly prefs: ChatBlockPrefs
  readonly updatePrefs: (update: (cur: ChatBlockPrefs) => ChatBlockPrefs) => void
  /** The server leaves broadcasts out of the pages it sends, so this one is not only a display choice. */
  readonly onToggleBroadcasts: () => void
  readonly hiddenInternalCount: number
  readonly hiddenBroadcastCount: number
  readonly hasEarlier: boolean
  readonly isLoading: boolean
  readonly onLoadEarlier: () => void
  readonly mobile: boolean
  readonly isBtwOpen: boolean
  readonly onToggleBtw: () => void
  readonly companionView: CompanionSideView | null
  readonly onToggleCompanion: (view: CompanionSideView) => void
}) {
  const { prefs, updatePrefs, mobile } = props
  const [displayOpen, setDisplayOpen] = useState(false)
  const isCodeOpen = props.companionView === 'code'
  const isDebugOpen = props.companionView === 'debug'
  const toggleFromMenu = (view: CompanionSideView) => {
    setDisplayOpen(false)
    props.onToggleCompanion(view)
  }
  const thinking = `추론: ${thinkingModeLabel(prefs.thinking)}`
  const tools = `도구: ${toolsModeLabel(prefs.tools)}`
  const internal = `메모리·내부: ${internalModeLabel(prefs.internal)}`
  const cacheHit = `캐시 적중률: ${internalModeLabel(prefs.cacheHit)}`
  const broadcast = `방송: ${internalModeLabel(prefs.broadcast)}`
  return html`
    <div className="kp-chat-toolbar">
      <div className="kp-pill-row">
        <${PopoverMenu}
          triggerLabel="표시 ▾"
          triggerClassName="btn-ghost kp-toggle-btn"
          triggerTestId="chat-display-menu"
          popoverTestId="chat-display-popover"
          ariaLabel="대화 블록 표시 설정"
          open=${displayOpen}
          onOpenChange=${setDisplayOpen}
          fitViewport=${mobile}
          triggerTitle=${[thinking, tools, internal, cacheHit, broadcast].join(' · ')}
          closeOnSelect=${false}
          items=${[
            {
              id: 'thinking',
              testId: 'chat-toggle-thinking',
              label: thinking,
              shortcut: 'Alt+T',
              onSelect: () => updatePrefs((cur) => ({ ...cur, thinking: nextThinkingMode(cur.thinking) })),
            },
            {
              id: 'tools',
              testId: 'chat-toggle-tools',
              label: tools,
              onSelect: () => updatePrefs((cur) => ({ ...cur, tools: nextToolsMode(cur.tools) })),
            },
            {
              id: 'internal',
              testId: 'chat-toggle-internal',
              label: withCount(internal, props.hiddenInternalCount),
              onSelect: () => updatePrefs((cur) => ({ ...cur, internal: nextInternalMode(cur.internal) })),
            },
            {
              id: 'cacheHit',
              testId: 'chat-toggle-cache-hit',
              label: cacheHit,
              onSelect: () => updatePrefs((cur) => ({ ...cur, cacheHit: nextInternalMode(cur.cacheHit) })),
            },
            {
              id: 'broadcast',
              testId: 'chat-toggle-broadcast',
              label: withCount(broadcast, props.hiddenBroadcastCount),
              onSelect: props.onToggleBroadcasts,
            },
            ...(mobile ? [{
              id: 'code',
              separatorBefore: true,
              label: isCodeOpen ? '코드 · 변경 닫기' : '코드 · 변경 열기',
              onSelect: () => toggleFromMenu('code'),
            }, {
              id: 'debug',
              label: isDebugOpen ? '디버그 닫기' : '디버그 열기',
              onSelect: () => toggleFromMenu('debug'),
            }] : []),
          ]}
        />
        <${ChatPictureControls} picture=${props.picture} shortcuts=${props.shortcuts} />
        ${props.hasEarlier && html`
          <button type="button" className="btn-ghost" disabled=${props.isLoading} onClick=${props.onLoadEarlier}>
            이전 대화 불러오기
          </button>
        `}
      </div>
      ${!mobile && html`
        <div className="kp-pill-row">
          <button
            type="button"
            className="btn-ghost"
            aria-pressed=${props.isBtwOpen ? 'true' : 'false'}
            onClick=${props.onToggleBtw}
          >
            /btw 사이드 질의
          </button>
          <button
            type="button"
            className="btn-ghost"
            aria-pressed=${isCodeOpen ? 'true' : 'false'}
            data-testid="chat-toggle-code"
            onClick=${() => props.onToggleCompanion('code')}
          >
            코드 · 변경
          </button>
          <button
            type="button"
            className="btn-ghost"
            aria-pressed=${isDebugOpen ? 'true' : 'false'}
            onClick=${() => props.onToggleCompanion('debug')}
          >
            ${isDebugOpen ? 'Debug 닫기 (⌘.)' : 'Debug 열기 (⌘.)'}
          </button>
        </div>
      `}
    </div>
  `
}
