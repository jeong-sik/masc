/**
 * Whether a Keeper asks in its chat before it uses a tool. The choice is not in the Keeper's file and is saved at once,
 * so it stands apart from the fields that are written together with 「저장」.
 */

import { useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { ReadAgain } from '../../components/common/read-state'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { failureOutcome } from '../runtime/write-outcome'
import { APPROVAL_WORDS, loadKeeperToolApprovalModes, setKeeperToolApprovalMode, TOOL_APPROVAL_MODES_KEY, toolApprovalModeOf } from './keeper-tool-approval-modes'
import type { KeeperToolApprovalMode, KeeperToolApprovalModesData } from './types'

const CHOICES: readonly KeeperToolApprovalMode[] = ['auto', 'yolo']

/** The server keeps the choice only of a Keeper that has been turned on. */
const NEVER_TURNED_ON = 404

interface KeeperChatApprovalCardProps {
  readonly keeperName: string
  /** The Keeper's file lets its client use its own tools without limits. The server holds that back while the Keeper
   *  asks, so the choice here also decides whether those tools run commands and change files unasked. */
  readonly clientToolsUnlimited: boolean
}

/** The header above reads the choice and follows its notices. */
export function KeeperChatApprovalCard(props: KeeperChatApprovalCardProps) {
  return html`<${ApprovalChoice} key=${props.keeperName} ...${props} />`
}

function ApprovalChoice({ keeperName, clientToolsUnlimited }: KeeperChatApprovalCardProps) {
  const read = resourceCache.observe<KeeperToolApprovalModesData>(TOOL_APPROVAL_MODES_KEY).value
  const mode = toolApprovalModeOf(keeperName)
  const [saving, setSaving] = useState(false)
  const [trouble, setTrouble] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const savingRef = useRef(false)
  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])
  if (mode === null && read.kind !== 'failed') return null

  const choose = async (next: KeeperToolApprovalMode) => {
    if (savingRef.current) return
    const targetKeeper = keeperName
    const startEpoch = currentSessionEpoch()
    savingRef.current = true
    setSaving(true)
    setTrouble(null)
    try {
      const saved = await setKeeperToolApprovalMode(targetKeeper, next)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!saved.ok) {
        if (failureOutcome(saved.error.kind) !== 'refused') {
          setTrouble('승인 모드 변경 결과를 확인하지 못했습니다. 다시 보내기 전에 현재 값을 확인하세요.')
          return
        }
        setTrouble(saved.error.status === NEVER_TURNED_ON
          ? '이 Keeper를 한 번 켠 뒤에 바꿀 수 있습니다.'
          : `바꾸지 못했습니다 · ${saved.error.message}`)
      } else if (saved.value.unlogged !== null) {
        setTrouble(`바꿨지만 누가 바꿨는지 기록하지 못했습니다 · ${saved.value.unlogged}`)
      }
    } finally {
      savingRef.current = false
      if (mountedRef.current) setSaving(false)
    }
  }

  return html`
    <section className="kp-card kp-models" aria-labelledby="keeper-chat-approval-title" data-testid="keeper-chat-approval">
      <div className="kp-card-head">
        <h3 id="keeper-chat-approval-title">대화 중 승인</h3>
      </div>
      <p>Add-on 도구, 공유 폴더로 보내는 파일, 코드에 다는 메모, 하는 일을 알 수 없는 도구를 쓰기 전에 대화에서 물을지 정합니다. MASC 도구로 하는 명령 실행과 파일 고치기, 외부 서비스에 쓰기는 위의 「도구 승인 생략」이 정합니다. 맥 앱을 조작하는 일은 여기서 무엇을 골라도 매번 승인을 거칩니다.</p>
      ${clientToolsUnlimited && html`
        <div className="ap-error sev-warn" role="status" data-testid="keeper-chat-approval-frees-client-tools">
          ${mode === 'yolo'
            ? '「CLI 내장 도구」가 「제한 없이」라서, 그 도구는 지금 승인 없이 명령을 실행하고 파일을 고칩니다.'
            : `「CLI 내장 도구」가 「제한 없이」로 저장되어 있습니다. 「${APPROVAL_WORDS.yolo}」을 고르면 다음 턴부터 그 도구가 승인 없이 명령을 실행하고 파일을 고칩니다.`}
        </div>
      `}
      ${mode !== null && html`
        <select
          className="kp-input"
          aria-labelledby="keeper-chat-approval-title"
          value=${mode}
          disabled=${saving}
          aria-busy=${saving}
          onChange=${(event: SyntheticEvent<HTMLSelectElement>) => {
            const next = CHOICES.find((choice) => choice === event.currentTarget.value)
            if (next !== undefined) void choose(next)
          }}
        >
          ${CHOICES.map((choice) => html`<option key=${choice} value=${choice}>${APPROVAL_WORDS[choice]}</option>`)}
        </select>
        <p>고르면 바로 저장됩니다.</p>
      `}
      ${trouble !== null && html`<div className="ap-error" role="alert">${trouble}</div>`}
      ${read.kind === 'failed' && html`<div className="ap-error" role="alert">지금 무엇으로 되어 있는지 읽지 못했습니다 · ${read.error.message}</div>`}
      ${read.kind === 'value' && read.refreshError !== undefined && html`<div className="ap-error" role="alert">다시 읽지 못해 앞서 읽은 값을 보이고 있습니다 · ${read.refreshError.message}</div>`}
      <${ReadAgain} reads=${[read]} onReread=${() => loadKeeperToolApprovalModes('manual')} />
    </section>
  `
}
