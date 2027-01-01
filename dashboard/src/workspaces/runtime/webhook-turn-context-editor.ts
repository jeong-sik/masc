import type { SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isPullContext, type ContextDraft } from './webhook-turn-context'
import type { WebhookProtocol } from './webhook-protocols'
import './webhook-condition-editor.css'

interface Props {
  value?: ContextDraft
  protocol: WebhookProtocol
  identity: 'installation' | 'keeper'
  disabled: boolean
  onChange: (value: ContextDraft) => void
}

export function WebhookTurnContextEditor({ value, disabled, protocol, identity, onChange }: Props) {
  const publicPull = protocol === 'github_v1' && identity === 'installation'
  return html`
    <div className="rack-wh-conditions rack-wh-form-grid">
      <label className="rack-wh-form-wide">
        <span>Keeper에 전달할 정보</span>
        <select value=${value?.kind ?? 'none'} disabled=${disabled}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) => {
            const kind = e.currentTarget.value
            if (kind === 'none' || kind === 'fields' || isPullContext(kind)) {
              onChange({ kind, paths: value?.paths ?? '' })
            }
          }}>
          <option value="none">기본 동작 유지</option>
          <option value="fields">선택한 본문 값</option>
          ${(publicPull || isPullContext(value?.kind)) && html`
            <option value="github_public_pull_request_receipt" disabled=${!publicPull}>공개 GitHub PR 수신 정보만</option>
            <option value="github_public_pull_request" disabled=${!publicPull}>공개 GitHub PR 상태 조회</option>
          `}
        </select>
      </label>
      ${value?.kind === 'fields' && html`
        <label className="rack-wh-form-wide">
          <span>본문 경로 · 한 줄에 하나씩</span>
          <textarea className="mono" rows="3" spellCheck=${false} disabled=${disabled}
            value=${value.paths} placeholder=${'/number\n/action'}
            onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => onChange({ kind: 'fields', paths: e.currentTarget.value })} />
        </label>
        <div className="rack-wh-key-note rack-wh-form-wide">
          정수, 참·거짓, 전달 조건에서 허용한 문자열만 보냅니다. 자유 작성 글은 제외합니다.
          끝에 공백이 있는 경로는 <code>"/order "</code>처럼 따옴표로 감싸세요.
        </div>
      `}
      ${value && isPullContext(value.kind) && html`
        <div className="rack-wh-key-note rack-wh-form-wide">
          ${value.kind === 'github_public_pull_request_receipt'
            ? '서명된 알림에서 PR 번호와 수신 당시 커밋, 상태를 전달합니다. 서버가 GitHub에 추가 요청을 보내지 않습니다.'
            : 'GitHub.com에서 공개 PR 상태를 조회해 수신 커밋과 함께 보냅니다.'}
          전달 조건의 <code>/repository/full_name</code>에 저장소 한 곳을, <code>/action</code>에 받을 동작을 지정하세요.
        </div>
      `}
    </div>
  `
}
