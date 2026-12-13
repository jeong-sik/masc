// Live abstracted Slack & Discord thread preview primitives for Settings → 메신저 커넥터.
// Pure semantic HTML styled with MASC OKLCH tokens via connectors-panel.css (zero inline hex, zero external images).

import type { ReactElement } from 'react'
import { html } from '../../lib/html'
import type { TriggerPolicyMode } from './connectors-shared'

const OPERATOR_AVATAR_STYLE = {
  borderColor: 'var(--info-border)',
  color: 'var(--info-fg)',
} as const

const COMPACT_PREVIEW_BODY_STYLE = {
  padding: 'var(--sp-2)',
} as const

interface PolicyScenarioMeta {
  readonly tag: string
  readonly foot: string
}

const SLACK_POLICY_META: Readonly<Record<TriggerPolicyMode, PolicyScenarioMeta>> = {
  mention_or_thread: {
    tag: '미리보기 · @멘션 + 스레드',
    foot: '일반 잡담에는 끼어들지 않고, @부른 스레드에서는 매번 멘션 없이 자연스럽게 이어서 답합니다.',
  },
  mention_only: {
    tag: '미리보기 · @멘션만 응답',
    foot: '이미 대화 중인 스레드라도 @sangsu 를 직접 부르지 않으면 답장하지 않습니다.',
  },
  all: {
    tag: '미리보기 · 모든 글 응답',
    foot: '채널에 사람이 올리는 모든 메시지에 @멘션 없이 바로 답장합니다. 전용 1:1/업무 채널에 추천합니다.',
  },
  user_only: {
    tag: '미리보기 · 관리자 1명 + 버튼 승인',
    foot: '지정한 관리자의 메시지만 응답하며, 위험한 도구 실행 전 Slack 채팅창에 [승인] [거절] 버튼이 뜹니다.',
  },
}

function renderSlackPolicyMessages(policyMode: TriggerPolicyMode, operatorDisplay: string): ReactElement {
  switch (policyMode) {
    case 'mention_or_thread':
      return html`
        <div className="cmsg is-dim">
          <span className="cmsg-av" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:02</span>
              <span className="cmsg-outcome">답장 안 함</span>
            </div>
            <div className="cmsg-text">오늘 배포 오후 4시 맞나요?</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:05</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 열린 PR 상태 요약해줘</div>
          </div>
        </div>
        <div className="cthread">
          <div className="cmsg">
            <span className="cmsg-av bot" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:05</span>
                <span className="cmsg-outcome ok">응답함</span>
              </div>
              <div className="ctool-card">
                <span><span className="ctool-ok">✓</span> PR 목록 조회 완료 · 3건</span>
                <span className="conn-muted mono">3건</span>
              </div>
              <div className="cmsg-text">현재 열린 PR은 3건이고, 모두 CI 통과 상태입니다.</div>
            </div>
          </div>
          <div className="cmsg">
            <span className="cmsg-av" aria-hidden="true">민</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">민수</span>
                <span className="cmsg-time">14:06</span>
                <span className="cmsg-outcome info">스레드 후속 질문</span>
              </div>
              <div className="cmsg-text">리뷰 안 끝난 것만 골라줘</div>
            </div>
          </div>
          <div className="cmsg">
            <span className="cmsg-av bot" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:06</span>
                <span className="cmsg-outcome ok">멘션 없이 이어서 응답</span>
              </div>
              <div className="cmsg-text">#58999 하나만 리뷰 대기 중입니다.</div>
            </div>
          </div>
        </div>
      `
    case 'mention_only':
      return html`
        <div className="cmsg">
          <span className="cmsg-av" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:05</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 열린 PR 상태 요약해줘</div>
          </div>
        </div>
        <div className="cthread">
          <div className="cmsg">
            <span className="cmsg-av bot" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:05</span>
                <span className="cmsg-outcome ok">@멘션 응답</span>
              </div>
              <div className="cmsg-text">열린 PR 3건 모두 CI 통과 상태입니다.</div>
            </div>
          </div>
          <div className="cmsg is-dim">
            <span className="cmsg-av" aria-hidden="true">민</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">민수</span>
                <span className="cmsg-time">14:06</span>
                <span className="cmsg-outcome">답장 안 함 (@멘션 필요)</span>
              </div>
              <div className="cmsg-text">리뷰 안 끝난 것만 골라줘</div>
            </div>
          </div>
        </div>
      `
    case 'all':
      return html`
        <div className="cmsg">
          <span className="cmsg-av" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:02</span>
            </div>
            <div className="cmsg-text">오늘 배포 전 체크리스트 뽑아줘</div>
          </div>
        </div>
        <div className="cthread">
          <div className="cmsg">
            <span className="cmsg-av bot" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:02</span>
                <span className="cmsg-outcome ok">멘션 없이 바로 응답</span>
              </div>
              <div className="cmsg-text">1) main CI 통과 확인 · 2) 백엔드 바이너리 재시작 · 3) 헬스체크 확인</div>
            </div>
          </div>
        </div>
      `
    case 'user_only':
      return html`
        <div className="cmsg is-dim">
          <span className="cmsg-av" aria-hidden="true">팀</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">다른 팀원</span>
              <span className="cmsg-time">14:04</span>
              <span className="cmsg-outcome">무시됨 (지정 관리자 아님)</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 서버 재시작해줘</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av" style=${OPERATOR_AVATAR_STYLE} aria-hidden="true">관</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">관리자 (${operatorDisplay})</span>
              <span className="cmsg-time">14:05</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 배포 스크립트 실행해줘</div>
          </div>
        </div>
        <div className="cthread">
          <div className="cmsg">
            <span className="cmsg-av bot" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:05</span>
                <span className="cmsg-outcome warn">승인 대기 중</span>
              </div>
              <div className="capprove-card">
                <div><strong>도구 실행 승인 요청</strong> · <code>deploy.sh --prod</code></div>
                <div className="capprove-btns">
                  <span className="capprove-yes">✓ 승인</span>
                  <span className="capprove-no">✕ 거절</span>
                </div>
              </div>
            </div>
          </div>
        </div>
      `
  }
}

export function SlackPolicyPreview({
  policyMode,
  operatorId,
}: {
  readonly policyMode: TriggerPolicyMode
  readonly operatorId?: string
}): ReactElement {
  const meta = SLACK_POLICY_META[policyMode]
  const operatorDisplay = operatorId?.trim() || 'U0123...'
  return html`
    <div className="chat-preview" data-testid="slack-policy-preview" data-policy-mode=${policyMode} aria-label="Slack 실제 동작 미리보기">
      <div className="chat-preview-bar">
        <span className="chat-preview-chan"><span aria-hidden="true">#</span> dev-masc</span>
        <span className="chat-preview-tag">${meta.tag}</span>
      </div>
      <div className="chat-preview-body">
        ${renderSlackPolicyMessages(policyMode, operatorDisplay)}
      </div>
      <div className="chat-preview-foot">${meta.foot}</div>
    </div>
  `
}

const DISCORD_POLICY_META: Readonly<Record<TriggerPolicyMode, PolicyScenarioMeta>> = {
  mention_or_thread: {
    tag: '미리보기 · @멘션 + 스레드',
    foot: '일반 잡담에는 끼어들지 않고, @부른 스레드에서는 매번 멘션 없이 자연스럽게 이어서 답합니다.',
  },
  mention_only: {
    tag: '미리보기 · @멘션만 응답',
    foot: '스레드 안에서도 @sangsu 를 직접 부르지 않으면 답장하지 않습니다.',
  },
  all: {
    tag: '미리보기 · 모든 글 응답',
    foot: '연결된 채널에 사람이 올리는 모든 메시지에 @멘션 없이 바로 답장합니다.',
  },
  user_only: {
    tag: '미리보기 · 지정 사용자 1명만 응답',
    foot: '지정한 Discord 사용자 ID가 보낸 메시지에만 응답하고, 다른 팀원 메시지는 무시합니다.',
  },
}

function renderDiscordPolicyMessages(policyMode: TriggerPolicyMode, operatorDisplay: string): ReactElement {
  switch (policyMode) {
    case 'mention_or_thread':
      return html`
        <div className="cmsg is-dim">
          <span className="cmsg-av discord" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:02</span>
              <span className="cmsg-outcome">답장 안 함</span>
            </div>
            <div className="cmsg-text">오늘 배포 오후 4시 맞나요?</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:05</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 열린 PR 상태 요약해줘</div>
          </div>
        </div>
        <div className="cthread">
          <div className="cmsg">
            <span className="cmsg-av bot discord" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:05</span>
                <span className="cmsg-outcome ok">응답함</span>
              </div>
              <div className="cmsg-text">현재 열린 PR은 3건이고, 모두 CI 통과 상태입니다.</div>
            </div>
          </div>
          <div className="cmsg">
            <span className="cmsg-av discord" aria-hidden="true">민</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">민수</span>
                <span className="cmsg-time">14:06</span>
                <span className="cmsg-outcome info">스레드 후속 질문</span>
              </div>
              <div className="cmsg-text">리뷰 안 끝난 것만 골라줘</div>
            </div>
          </div>
          <div className="cmsg">
            <span className="cmsg-av bot discord" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:06</span>
                <span className="cmsg-outcome ok">멘션 없이 이어서 응답</span>
              </div>
              <div className="cmsg-text">#58999 하나만 리뷰 대기 중입니다.</div>
            </div>
          </div>
        </div>
      `
    case 'mention_only':
      return html`
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:05</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 열린 PR 상태 요약해줘</div>
          </div>
        </div>
        <div className="cthread">
          <div className="cmsg">
            <span className="cmsg-av bot discord" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">14:05</span>
                <span className="cmsg-outcome ok">@멘션 응답</span>
              </div>
              <div className="cmsg-text">열린 PR 3건 모두 CI 통과 상태입니다.</div>
            </div>
          </div>
          <div className="cmsg is-dim">
            <span className="cmsg-av discord" aria-hidden="true">민</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">민수</span>
                <span className="cmsg-time">14:06</span>
                <span className="cmsg-outcome">답장 안 함 (@멘션 필요)</span>
              </div>
              <div className="cmsg-text">리뷰 안 끝난 것만 골라줘</div>
            </div>
          </div>
        </div>
      `
    case 'all':
      return html`
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">14:02</span>
            </div>
            <div className="cmsg-text">오늘 배포 전 체크리스트 뽑아줘</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av bot discord" aria-hidden="true">S</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">sangsu</span>
              <span className="cmsg-app">APP</span>
              <span className="cmsg-time">14:02</span>
              <span className="cmsg-outcome ok">멘션 없이 바로 응답</span>
            </div>
            <div className="cmsg-text">1) main CI 통과 확인 · 2) 백엔드 재시작 · 3) 헬스체크 확인</div>
          </div>
        </div>
      `
    case 'user_only':
      return html`
        <div className="cmsg is-dim">
          <span className="cmsg-av discord" aria-hidden="true">팀</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">다른 팀원</span>
              <span className="cmsg-time">14:04</span>
              <span className="cmsg-outcome">무시됨 (지정 관리자 아님)</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 서버 재시작해줘</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av discord" style=${OPERATOR_AVATAR_STYLE} aria-hidden="true">관</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">지정 관리자 (${operatorDisplay})</span>
              <span className="cmsg-time">14:05</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 오늘 배포 상태 정리해줘</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av bot discord" aria-hidden="true">S</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">sangsu</span>
              <span className="cmsg-app">APP</span>
              <span className="cmsg-time">14:05</span>
              <span className="cmsg-outcome ok">지정 관리자 요청에 응답</span>
            </div>
            <div className="cmsg-text">최근 배포 체크리스트와 테스트 결과를 정리했습니다.</div>
          </div>
        </div>
      `
  }
}

export function DiscordPolicyPreview({
  policyMode,
  operatorId,
}: {
  readonly policyMode: TriggerPolicyMode
  readonly operatorId?: string
}): ReactElement {
  const meta = DISCORD_POLICY_META[policyMode]
  const operatorDisplay = operatorId?.trim() || '123456789...'
  return html`
    <div className="chat-preview" data-testid="discord-policy-preview" data-policy-mode=${policyMode} aria-label="Discord 실제 동작 미리보기">
      <div className="chat-preview-bar">
        <span className="chat-preview-chan"><span aria-hidden="true">#</span> dev-masc · MASC Lab</span>
        <span className="chat-preview-tag">${meta.tag}</span>
      </div>
      <div className="chat-preview-body">
        ${renderDiscordPolicyMessages(policyMode, operatorDisplay)}
      </div>
      <div className="chat-preview-foot">${meta.foot}</div>
    </div>
  `
}

export function SlackModeVisual({
  mode,
}: {
  readonly mode: 'dedicated' | 'shared'
}): ReactElement {
  if (mode === 'dedicated') {
    return html`
      <div className="mode-visual" data-testid="slack-mode-visual" data-mode="dedicated" aria-label="전용 봇 Slack 표시 예시">
        <div className="slack-mini-nav">
          <span className="slack-mini-section">Slack 앱 목록</span>
          <span className="slack-mini-item is-hi">
            <span className="conn-dot ok" aria-hidden="true"></span>
            <span>sangsu</span>
            <span className="cmsg-app">APP</span>
          </span>
          <span className="slack-mini-item">
            <span className="conn-dot ok" aria-hidden="true"></span>
            <span>luna</span>
            <span className="cmsg-app">APP</span>
          </span>
          <span className="slack-mini-section">지원 기능</span>
          <span className="conn-muted">DM · 실시간 스트리밍 · 파일 · 버튼 승인</span>
        </div>
        <div className="chat-preview-body" style=${COMPACT_PREVIEW_BODY_STYLE}>
          <div className="cmsg">
            <span className="cmsg-av bot" aria-hidden="true">S</span>
            <div className="cmsg-main">
              <div className="cmsg-head">
                <span className="cmsg-name">sangsu</span>
                <span className="cmsg-app">APP</span>
                <span className="cmsg-time">방금 전</span>
                <span className="cmsg-outcome ok">전용 봇 표시 예시</span>
              </div>
              <div className="ctool-card">
                <span><span className="ctool-ok">✓</span> 코드 검색 완료 · 2개 파일 확인</span>
                <span className="conn-muted mono">0.8s</span>
              </div>
              <div className="cmsg-text">DM이나 초대된 채널에서 <strong>@sangsu</strong>처럼 각 Keeper 이름으로 따로 나타납니다.</div>
            </div>
          </div>
        </div>
      </div>
    `
  }

  return html`
    <div className="mode-visual" data-testid="slack-mode-visual" data-mode="shared" aria-label="공용 봇 표시 예시">
      <div className="slack-mini-nav">
        <span className="slack-mini-section">공용 봇 1개로 분배</span>
        <span className="slack-mini-item is-hi">#ops-alerts → luna</span>
        <span className="slack-mini-item">#dev-chat → sol</span>
      </div>
      <div className="chat-preview-body" style=${COMPACT_PREVIEW_BODY_STYLE}>
        <div className="cmsg">
          <span className="cmsg-av bot-alt" aria-hidden="true">M</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">MASC 공용 봇</span>
              <span className="cmsg-app">APP</span>
              <span className="cmsg-outcome">공용 봇 표시 예시</span>
            </div>
            <div className="cmsg-text">Slack 앱을 1개만 만들고, 채널마다 어떤 Keeper가 대신 답할지 연결하는 방식입니다.</div>
          </div>
        </div>
      </div>
    </div>
  `
}

type DiscordStance = 'passive' | 'wake' | 'ignore'

const DISCORD_STANCE_META: Readonly<Record<DiscordStance, PolicyScenarioMeta>> = {
  passive: {
    tag: '미리보기 · 맥락만 기억',
    foot: '평소에는 조용히 읽고 기억해 두었다가, 나중에 @멘션할 때 앞 대화를 알고 답합니다.',
  },
  wake: {
    tag: '미리보기 · 중요하면 스스로 깨어남',
    foot: '@멘션이 없어도 장애·질문 등 개입이 필요하다고 판단하면 스스로 답장합니다.',
  },
  ignore: {
    tag: '미리보기 · 무시하기',
    foot: '@멘션 없는 일반 메시지는 아예 읽지 않고 지나갑니다. (컨텍스트 절약)',
  },
}

function renderDiscordStanceMessages(stance: DiscordStance): ReactElement {
  switch (stance) {
    case 'passive':
      return html`
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">지</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">지훈</span>
              <span className="cmsg-time">15:10</span>
              <span className="cmsg-outcome info">조용히 기억함 (답장 X)</span>
            </div>
            <div className="cmsg-text">참고로 스테이징 DB 점검 내일 오전 10시야</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">15:25</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 내일 DB 점검 몇 시였지?</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av bot discord" aria-hidden="true">S</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">sangsu</span>
              <span className="cmsg-app">APP</span>
              <span className="cmsg-time">15:25</span>
              <span className="cmsg-outcome ok">기억한 맥락으로 답변</span>
            </div>
            <div className="cmsg-text">조금 전 지훈님이 내일 오전 10시라고 공유하셨어요.</div>
          </div>
        </div>
      `
    case 'wake':
      return html`
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">지</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">지훈</span>
              <span className="cmsg-time">15:10</span>
            </div>
            <div className="cmsg-text">방금 배포하고 API 500 에러가 계속 나는데 로그 보신 분?</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av bot discord" aria-hidden="true">S</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">sangsu</span>
              <span className="cmsg-app">APP</span>
              <span className="cmsg-time">15:10</span>
              <span className="cmsg-outcome ok">스스로 깨어나 응답</span>
            </div>
            <div className="cmsg-text">최근 로그 확인해 보니 <code>slackApps</code> 스키마 불일치 오류입니다. 백엔드 재시작이 필요합니다.</div>
          </div>
        </div>
      `
    case 'ignore':
      return html`
        <div className="cmsg is-dim">
          <span className="cmsg-av discord" aria-hidden="true">지</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">지훈</span>
              <span className="cmsg-time">15:10</span>
              <span className="cmsg-outcome">읽지 않음 (무시)</span>
            </div>
            <div className="cmsg-text">오늘 점심 뭐 드실 건가요?</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av discord" aria-hidden="true">민</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">민수</span>
              <span className="cmsg-time">15:15</span>
            </div>
            <div className="cmsg-text"><span className="cmsg-mention">@sangsu</span> 이 브랜치 테스트 상태 봐줘</div>
          </div>
        </div>
        <div className="cmsg">
          <span className="cmsg-av bot discord" aria-hidden="true">S</span>
          <div className="cmsg-main">
            <div className="cmsg-head">
              <span className="cmsg-name">sangsu</span>
              <span className="cmsg-app">APP</span>
              <span className="cmsg-time">15:15</span>
              <span className="cmsg-outcome ok">@멘션에만 응답</span>
            </div>
            <div className="cmsg-text">확인했습니다. 모든 테스트가 통과했습니다.</div>
          </div>
        </div>
      `
  }
}

export function DiscordStancePreview({
  stance,
}: {
  readonly stance: DiscordStance
}): ReactElement {
  const meta = DISCORD_STANCE_META[stance]
  return html`
    <div className="chat-preview" data-testid="discord-stance-preview" data-stance=${stance} aria-label="Discord 멘션 없는 글 동작 미리보기">
      <div className="chat-preview-bar">
        <span className="chat-preview-chan"><span aria-hidden="true">#</span> dev-masc · MASC Lab</span>
        <span className="chat-preview-tag">${meta.tag}</span>
      </div>
      <div className="chat-preview-body">
        ${renderDiscordStanceMessages(stance)}
      </div>
      <div className="chat-preview-foot">${meta.foot}</div>
    </div>
  `
}
