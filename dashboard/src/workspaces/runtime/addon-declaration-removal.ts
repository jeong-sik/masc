/**
 * Lanes → Add-ons: takes one installation off the server by deleting its
 * declaration file. The declaration card offers it for a module that has a
 * file, on or off; the rack offers it for a file the server does not load.
 *
 * The file is read when the button is pressed, and the confirmation is about
 * that revision only: the server deletes nothing when the file has changed.
 */

import { useRef, useState } from 'react'
import { apiGet, apiMutate, currentSessionEpoch, isEpochCurrent, type ApiError } from '../../core'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'
import {
  DECLARATION_PATH,
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  type DeclarationDocument,
  type DeclarationReceipt,
} from './addon-declaration'
import { failureOutcome } from './write-outcome'

export interface AddonDeclarationRemovalProps {
  readonly sourcePath: string
  /** The installation the list shows for this file; null when the server read none from it. */
  readonly installationId: string | null
  readonly disabled: boolean
  /** Called when the server deleted the file. The list still shows it. */
  readonly onRemoved: () => void
}

type Step =
  | { readonly kind: 'idle' }
  | { readonly kind: 'busy' }
  | { readonly kind: 'asking'; readonly file: DeclarationDocument }
  | { readonly kind: 'stopped'; readonly reason: string }

/** The row that holds the button wraps, so a message or the confirmation takes the line under it. */
const OWN_LINE = { width: '100%' } as const

function failureText(error: ApiError): string {
  if (error.kind === 'conflict_cas') return '파일이 그사이 바뀌어서 지우지 않았습니다. 바뀐 내용을 확인하고 다시 눌러 주세요.'
  return failureOutcome(error.kind) === 'refused'
    ? `파일을 지우지 않았습니다: ${error.message}`
    : `파일이 지워졌는지 확인하지 못했습니다(${error.message}). 모듈 목록을 새로고침하세요.`
}

function removedText(receipt: DeclarationReceipt): string {
  const removed = `${receipt.document.fileName} 등록을 해제했습니다.`
  return receipt.unconfirmed === null ? removed : `${removed} 디스크에 반영됐는지는 확인하지 못했습니다: ${receipt.unconfirmed}`
}

export function AddonDeclarationRemoval(props: AddonDeclarationRemovalProps) {
  const [step, setStep] = useState<Step>({ kind: 'idle' })
  const trigger = useRef<HTMLButtonElement>(null)

  const read = async (): Promise<Step> => {
    const startEpoch = currentSessionEpoch()
    const res = await apiGet<DeclarationDocument>(`${DECLARATION_PATH}?source_path=${encodeURIComponent(props.sourcePath)}`, {
      decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`),
    })
    if (!isEpochCurrent(startEpoch)) return { kind: 'idle' }
    if (!res.ok) {
      return { kind: 'stopped', reason: res.error.kind === 'not_found'
        ? '파일은 이미 없습니다. 목록을 새로고침해도 이 줄이 남으면, 워커가 남긴 기록에서 난 오류입니다.'
        : `선언 읽기 실패: ${res.error.message}` }
    }
    const named = res.value.installationId ?? null
    if (props.installationId !== null && named !== null && named !== props.installationId) {
      return { kind: 'stopped', reason: `이 파일은 이제 ${named} 설치의 선언이라 지우지 않았습니다. 모듈 목록을 새로고침하세요.` }
    }
    return { kind: 'asking', file: res.value }
  }

  const remove = async (file: DeclarationDocument): Promise<Step> => {
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
      mode: 'remove', file_name: file.fileName, expected_source_revision: file.sourceRevision,
    }, { decode: decodeDeclarationReceipt })
    if (!isEpochCurrent(startEpoch)) return { kind: 'idle' }
    if (!res.ok) return { kind: 'stopped', reason: failureText(res.error) }
    pushShellToast(removedText(res.value), 'success')
    props.onRemoved()
    return { kind: 'idle' }
  }

  const take = async (next: Promise<Step>) => {
    setStep({ kind: 'busy' })
    setStep(await next)
  }

  const cancel = () => {
    setStep({ kind: 'idle' })
    trigger.current?.focus()
  }

  return html`
    <button ref=${trigger} type="button" className="btn-ghost ap-danger-btn" data-testid="addon-declaration-remove"
      disabled=${props.disabled || step.kind === 'busy'} onClick=${() => void take(read())}>등록 해제</button>
    ${step.kind === 'stopped' && html`<div className="ap-error" role="alert" style=${OWN_LINE}>${step.reason}</div>`}
    ${step.kind === 'asking' && html`
      <div role="alertdialog" aria-label="등록 해제 확인" className="ap-inline-panel ap-inline-panel--err" style=${OWN_LINE}>
        <span style=${{ minWidth: 0, overflowWrap: 'anywhere' }}>
          <span className="mono">${step.file.fileName}</span> 파일을 지웁니다. 되돌릴 수 없습니다.
          실행 중인 워커는 서버가 설정 폴더를 빠짐없이 읽은 뒤에 멈춥니다. 「끄기」는 설정을 남기고 실행만 멈춥니다.
        </span>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
          <button type="button" className="btn-ghost" autoFocus=${true} onClick=${cancel}>취소</button>
          <button type="button" className="btn-primary ap-danger-solid" data-testid="addon-declaration-remove-go" disabled=${props.disabled}
            onClick=${() => void take(remove(step.file))}>파일 삭제 및 등록 해제</button>
        </div>
      </div>
    `}
  `
}
