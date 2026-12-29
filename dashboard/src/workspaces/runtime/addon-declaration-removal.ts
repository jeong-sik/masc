/**
 * Lanes → Add-ons: takes one installation off the server by deleting its
 * declaration file. The declaration card offers it for a module that has a
 * file, on or off; the rack offers it for a file the server does not load.
 *
 * The file is read when the button is pressed, and the confirmation is about
 * that revision only: the server deletes nothing when the file has changed.
 */

import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactNode } from 'react'
import { RefreshButton } from '../../components/primitives'
import { apiMutate, currentSessionEpoch, isEpochCurrent, type ApiError } from '../../core'
import { apiReadOnce } from '../../core/transport'
import { canRestoreFocus, deepestActiveElement } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import {
  DECLARATION_PATH,
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  type DeclarationDocument,
  type DeclarationReceipt,
} from './addon-declaration'
import { failureOutcome } from './write-outcome'
import type { ImpactTarget } from './addon-impact'
import { ImpactChanges, useInstallationImpact } from './addon-impact-view'

export interface AddonDeclarationRemovalProps {
  readonly sourcePath: string
  /** The installation the list shows for this file; null when the server read none from it. */
  readonly installationId: string | null
  readonly impactTarget?: ImpactTarget | null
  readonly impactKey?: string | null
  readonly disabled: boolean
  /** Called when the server deleted the file. The list still shows it. */
  readonly onRemoved: () => void
}

type Step =
  | { readonly kind: 'idle' }
  | { readonly kind: 'busy' }
  | { readonly kind: 'asking'; readonly file: DeclarationDocument; readonly target: ImpactTarget | null }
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

// Wiring changes independently of the declaration. Refresh the consequences,
// but never replace the file revision the operator agreed to remove.
function RemovalImpact({ target, wiring, controls }: {
  readonly target: ImpactTarget
  readonly wiring?: string | null
  readonly controls: (checking: boolean) => ReactNode
}) {
  const read = useInstallationImpact('remove', target, wiring)
  return html`
    <div className="la-topline">
      ${read.loading && html`<span role="status">현재 연결을 확인하고 있습니다.</span>`}
      <${RefreshButton} targetLabel="등록 해제 영향" reading=${read.loading} onRefresh=${read.refresh} />
    </div>
    ${read.error !== null && html`<p className="la-notice" role="status">등록 해제의 영향을 확인하지 못했습니다. ${read.error}</p>`}
    ${read.data && html`<${ImpactChanges} impact=${read.data} mode="remove" />`}
    ${controls(read.loading)}
  `
}

export function AddonDeclarationRemoval(props: AddonDeclarationRemovalProps) {
  const [step, setStep] = useState<Step>({ kind: 'idle' })
  const trigger = useRef<HTMLButtonElement>(null)
  const dialogRef = useRef<HTMLDivElement>(null)
  const reading = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const busyRef = useRef(false)
  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      reading.current?.abort()
    }
  }, [])

  const read = async (): Promise<Step> => {
    const startEpoch = currentSessionEpoch()
    reading.current?.abort()
    const controller = new AbortController()
    reading.current = controller
    const { signal } = controller
    const res = await apiReadOnce<DeclarationDocument>({
      method: 'GET', cache: 'no-store',
      path: `${DECLARATION_PATH}?source_path=${encodeURIComponent(props.sourcePath)}`,
    }, {
      signal,
      decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`),
    })
    if (!isEpochCurrent(startEpoch) || signal.aborted) return { kind: 'idle' }
    if (!res.ok) {
      return { kind: 'stopped', reason: res.error.kind === 'not_found'
        ? '파일은 이미 없습니다. 목록을 새로고침해도 이 줄이 남으면, 워커가 남긴 기록에서 난 오류입니다.'
        : `선언 읽기 실패: ${res.error.message}` }
    }
    const file = res.value
    if (file.sourcePath !== props.sourcePath) return { kind: 'stopped', reason: '선택한 파일과 읽은 파일이 다릅니다.' }
    const named = file.installationId ?? null
    if (props.installationId !== null && named !== null && named !== props.installationId) {
      return { kind: 'stopped', reason: `이 파일은 이제 ${named} 설치의 선언이라 지우지 않았습니다. 모듈 목록을 새로고침하세요.` }
    }
    // A broken file can still be removed. Never borrow an older installation's impact for it.
    const target = props.impactTarget
    if (!target || target.source_revision !== file.sourceRevision || target.installation_id !== named) {
      return { kind: 'asking', file, target: null }
    }
    return { kind: 'asking', file, target }
  }

  const remove = async (file: DeclarationDocument): Promise<Step> => {
    const startEpoch = currentSessionEpoch()
    const res = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
      mode: 'remove', file_name: file.fileName, expected_source_revision: file.sourceRevision,
    }, { decode: decodeDeclarationReceipt })
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return { kind: 'idle' }
    if (!res.ok) return { kind: 'stopped', reason: failureText(res.error) }
    pushShellToast(removedText(res.value), 'success')
    props.onRemoved()
    return { kind: 'idle' }
  }

  const take = async (run: () => Promise<Step>) => {
    if (busyRef.current) return
    busyRef.current = true
    setStep({ kind: 'busy' })
    try {
      const next = await run()
      if (mountedRef.current) setStep(next)
    } finally {
      busyRef.current = false
      if (mountedRef.current) {
        setStep((curr) => (curr.kind === 'busy' ? { kind: 'idle' } : curr))
      }
    }
  }

  const cancel = () => {
    const active = deepestActiveElement()
    const shouldRestore = canRestoreFocus(trigger.current) || (dialogRef.current?.contains(active) ?? false)
    setStep({ kind: 'idle' })
    if (shouldRestore && trigger.current?.isConnected) trigger.current.focus()
  }

  const controls = (checking: boolean) => step.kind === 'asking' && html`
    <div className="la-toolbar">
      <button type="button" className="btn-ghost" autoFocus=${true} onClick=${cancel}>취소</button>
      <button type="button" className="btn-primary ap-danger-solid" data-testid="addon-declaration-remove-go"
        disabled=${props.disabled || checking} onKeyDown=${preventRepeatedEnter} onClick=${() => void take(() => remove(step.file))}>파일 삭제 및 등록 해제</button>
    </div>
  `

  return html`
    <button ref=${trigger} type="button" className="btn-ghost ap-danger-btn" data-testid="addon-declaration-remove"
      disabled=${props.disabled || step.kind === 'busy'} aria-busy=${step.kind === 'busy'} onClick=${() => void take(read)}>등록 해제</button>
    ${step.kind === 'stopped' && html`<div className="ap-error" role="alert" style=${OWN_LINE}>${step.reason}</div>`}
    ${step.kind === 'asking' && html`
      <div
        ref=${dialogRef}
        role="alertdialog"
        aria-label="등록 해제 확인"
        className="ap-inline-panel ap-inline-panel--col ap-inline-panel--err"
        style=${OWN_LINE}
        onKeyDown=${(e: ReactKeyboardEvent) => {
          if (!isDismissEscape(e)) return
          e.preventDefault()
          e.stopPropagation()
          e.nativeEvent.stopPropagation()
          cancel()
        }}
      >
        <span style=${{ minWidth: 0, overflowWrap: 'anywhere' }}>
          <span className="mono">${step.file.fileName}</span> 파일을 지웁니다. 되돌릴 수 없습니다.
          실행 중인 워커는 서버가 설정 폴더를 빠짐없이 읽은 뒤에 멈춥니다. 「끄기」는 설정을 남기고 실행만 멈춥니다.
        </span>
        ${step.target
          ? html`<${RemovalImpact} wiring=${props.impactKey} target=${step.target} controls=${controls} />`
          : html`
            <p className="la-notice" role="status">목록에서 이 파일과 일치하는 설치 버전을 확인할 수 없습니다.</p>
            ${controls(false)}
          `}
      </div>
    `}
  `
}
