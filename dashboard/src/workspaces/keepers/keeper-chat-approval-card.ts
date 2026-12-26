/**
 * Whether a Keeper asks in its chat before it uses a tool. The choice is not in the Keeper's file and is saved at once,
 * so it stands apart from the fields that are written together with 「저장」.
 */

import { useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { APPROVAL_WORDS, setKeeperToolApprovalMode, toolApprovalModeOf } from './keeper-tool-approval-modes'
import type { KeeperToolApprovalMode } from './types'

const CHOICES: readonly KeeperToolApprovalMode[] = ['auto', 'yolo']

/** The header above reads the choice and follows its notices. */
export function KeeperChatApprovalCard({ keeperName }: { readonly keeperName: string }) {
  const mode = toolApprovalModeOf(keeperName)
  const [saving, setSaving] = useState(false)
  const [trouble, setTrouble] = useState<string | null>(null)
  if (mode === null) return null

  const choose = async (next: KeeperToolApprovalMode) => {
    setSaving(true)
    setTrouble(null)
    const saved = await setKeeperToolApprovalMode(keeperName, next)
    setSaving(false)
    if (!saved.ok) setTrouble(`바꾸지 못했습니다 · ${saved.error.message}`)
    else if (saved.value.unlogged !== null) setTrouble(`바꿨지만 누가 바꿨는지 기록하지 못했습니다 · ${saved.value.unlogged}`)
  }

  return html`
    <section className="kp-card kp-models" aria-labelledby="keeper-chat-approval-title" data-testid="keeper-chat-approval">
      <div className="kp-card-head">
        <h3 id="keeper-chat-approval-title">대화 중 승인</h3>
      </div>
      <p>Add-on 도구, 공유 폴더로 보내는 파일, 하는 일을 알 수 없는 도구를 쓰기 전에 대화에서 물을지 정합니다. 명령 실행, 파일 고치기, 외부 서비스는 위의 「도구 승인 생략」이 정합니다.</p>
      <select
        className="kp-input"
        aria-labelledby="keeper-chat-approval-title"
        value=${mode}
        disabled=${saving}
        onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
          const next = CHOICES.find((choice) => choice === event.currentTarget.value)
          if (next !== undefined) void choose(next)
        }}
      >
        ${CHOICES.map((choice) => html`<option key=${choice} value=${choice}>${APPROVAL_WORDS[choice]}</option>`)}
      </select>
      <p>고르면 바로 저장됩니다.</p>
      ${trouble !== null && html`<div className="ap-error" role="alert">${trouble}</div>`}
    </section>
  `
}
