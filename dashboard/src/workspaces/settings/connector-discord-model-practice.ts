import { useState, type ReactElement } from 'react'
import { html } from '../../lib/html'

// These numbers belong to the example only. The gateway resolves a fresh
// list for the bound Keeper when the person actually asks in Discord.
const replies = [
  { key: '1', label: '1 자동 선택', result: 'Keeper의 기본 순서대로 시도합니다.' },
  { key: '2', label: '2 모델 A', result: '이 질문에만 모델 A를 먼저 시도합니다.' },
  { key: '3', label: '3 모델 B', result: '이 질문에만 모델 B를 먼저 시도합니다.' },
  { key: '취소', label: '취소', result: '질문을 보내지 않고 선택을 닫습니다.' },
] as const

export function DiscordModelPractice({ botName }: { readonly botName?: string }): ReactElement {
  const [reply, setReply] = useState<(typeof replies)[number]>(replies[0])
  const mention = `@${botName?.trim() || '봇'}`
  return html`
    <details className="ap-disclosure conn-model-practice">
      <summary className="ap-disclosure-trigger">
        <span>이번 질문에 쓸 모델 고르기</span>
        <span className="conn-muted">답장 연습 <span className="conn-model-chevron" aria-hidden="true">⌄</span></span>
      </summary>
      <div className="ap-disclosure-body">
        <div className="chat-preview">
          <div className="chat-preview-bar">
            <span className="chat-preview-chan">Discord 대화 예시</span>
            <span className="conn-muted">실제 전송·비용 없음</span>
          </div>
          <div className="chat-preview-body">
            <div className="cmsg">
              <span className="cmsg-av operator" aria-hidden="true">나</span>
              <div className="cmsg-main">
                <strong className="cmsg-name">연결한 채널에서 봇을 멘션하세요</strong>
                <div className="cmsg-text">
                  <span className="cmsg-mention">${mention}</span>
                  <code>/모델 달은 왜 한쪽만 보일까?</code>
                </div>
              </div>
            </div>
            <div className="cmsg">
              <span className="cmsg-av bot" aria-hidden="true">봇</span>
              <div className="cmsg-main">
                <strong className="cmsg-name">어떤 모델을 먼저 쓰시겠습니까?</strong>
                <div className="conn-row-actions" role="group" aria-label="답장 연습용 선택지">
                  ${replies.map(option => html`
                    <button
                      key=${option.key}
                      type="button"
                      aria-pressed=${reply === option}
                      className=${reply === option ? 'btn-primary btn-sm' : 'btn-ghost btn-sm'}
                      onClick=${() => setReply(option)}
                    >${option.label}</button>
                  `)}
                </div>
              </div>
            </div>
            <div className="cmsg">
              <span className="cmsg-av operator" aria-hidden="true">나</span>
              <div className="cmsg-main">
                <strong className="cmsg-name">15분 안에 봇의 목록에 답장하세요</strong>
                <div className="cmsg-text" role="status" aria-atomic="true">
                  <span className="cmsg-mention">${mention}</span>
                  <code>/선택 ${reply.key}</code>
                  <div>${reply.result}</div>
                </div>
              </div>
            </div>
          </div>
          <div className="chat-preview-foot">
            실제 번호는 봇이 보낸 목록에서 확인하세요. 모델이 하나면 보내기와 취소만 가능합니다.
            실제 요청은 비용이 들 수 있고, 사용 한도에 따라 다른 모델이 답할 수 있습니다.
            연결한 도구의 자동 제출 설정은 그대로 적용됩니다.
          </div>
        </div>
      </div>
    </details>
  `
}
