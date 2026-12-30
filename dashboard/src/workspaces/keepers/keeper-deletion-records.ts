/**
 * Keeper deletions the server still holds a record of.
 *
 * A deleted Keeper leaves the roster as soon as the purge is accepted, while
 * its lanes, files and configuration are removed afterwards. When that cleanup
 * stops partway, this list is where the operator sees it and starts the rest
 * again. It reads the records on mount, when the workspace says it deleted a
 * Keeper, after a retry, and on request.
 */

import { html } from '../../lib/html'
import { useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import {
  fetchKeeperDeletions,
  retryKeeperDeletion,
  keeperDeletionStatus,
  type KeeperDeletionInventory,
  type KeeperPurgeResponse,
  type KeeperPurgeStatus,
} from '../../api/keeper-deletions'
import { reconcileDeletionDrafts } from './keeper-deletion-drafts'
import './keeper-deletion-records.css'

type DeletionRecordsRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'value'; readonly inventory: KeeperDeletionInventory; readonly refreshError: string | null }
  | { readonly kind: 'failed'; readonly error: string }

export interface KeeperDeletionSubmission {
  readonly name: string
  readonly epoch: number
  readonly receipt: KeeperPurgeResponse | null
}

export interface KeeperDeletionRecordsProps {
  readonly revision: number
  readonly submissions?: readonly KeeperDeletionSubmission[]
  readonly onRead?: (inventory: KeeperDeletionInventory) => void
}

function isEmpty(inventory: KeeperDeletionInventory): boolean {
  return inventory.operations.length === 0 && inventory.errors.length === 0
    && inventory.configurationErrors.length === 0
}

export function KeeperDeletionRecords({ revision, submissions = [], onRead }: KeeperDeletionRecordsProps) {
  const onReadRef = useRef(onRead)
  onReadRef.current = onRead
  const [read, setRead] = useState<DeletionRecordsRead>({ kind: 'loading' })
  const [retrying, setRetrying] = useState<string | null>(null)
  const mountedRef = useRef(true)
  // Only the newest read may land: an older answer would put back a row a
  // later read no longer has.
  const readGeneration = useRef(0)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const load = useCallback(async (signal?: AbortSignal) => {
    const epoch = currentSessionEpoch()
    const generation = ++readGeneration.current
    const result = await fetchKeeperDeletions(signal)
    if (!mountedRef.current || generation !== readGeneration.current || !isEpochCurrent(epoch)) return
    if (result.ok) {
      reconcileDeletionDrafts(epoch, result.value)
      setRead({ kind: 'value', inventory: result.value, refreshError: null })
      onReadRef.current?.(result.value)
      return
    }
    if (result.error.kind === 'aborted' || result.error.kind === 'epoch_stale') return
    const message = result.error.message
    setRead((previous) => previous.kind === 'value'
      ? { ...previous, refreshError: message }
      : { kind: 'failed', error: message })
  }, [])

  useEffect(() => {
    const controller = new AbortController()
    void load(controller.signal)
    return () => controller.abort()
  }, [load, revision])

  const retry = async (operation: KeeperPurgeStatus) => {
    const startEpoch = currentSessionEpoch()
    setRetrying(operation.operationId)
    const result = await retryKeeperDeletion(operation)
    if (!mountedRef.current) return
    setRetrying(null)
    if (!isEpochCurrent(startEpoch)) return
    if (result.ok) {
      pushShellToast(`${operation.keeperName}: 남은 정리를 다시 시작했습니다.`, 'success')
    } else {
      pushShellToast(`${operation.keeperName}: 정리 재시도 실패 · ${result.error.message}`, 'error')
    }
    await load()
  }

  const inventory = read.kind === 'value' ? read.inventory : null
  const readError = read.kind === 'failed' ? read.error : read.kind === 'value' ? read.refreshError : null
  if (submissions.length === 0 && (read.kind === 'loading'
    || (inventory && isEmpty(inventory) && readError === null))) return null
  const retryable = inventory?.operations.filter((operation) => operation.canRetry).length ?? 0

  return html`
    <details className="kp-deletions" data-testid="keeper-deletions" open=${submissions.length > 0}>
      <summary className="kp-activity-group-summary">
        <span className="kp-deletions-title">삭제 기록</span>
        ${inventory && html`<span className="kp-pill"><span className="tnum">${inventory.operations.length}</span>건</span>`}
        ${retryable > 0 && html`<span className="kp-pill" data-tone="warn">정리 남음 <span className="tnum">${retryable}</span></span>`}
        ${readError !== null && html`<span className="kp-pill" data-tone="bad">읽기 실패</span>`}
      </summary>
      <div className="kp-deletions-body" role="region" aria-label="Keeper 삭제 기록">
        ${submissions.map(({ name, receipt }) => {
          if (inventory && receipt && keeperDeletionStatus(inventory, receipt)) return null
          return html`<div role="status" key=${name}>
            ${name} · ${receipt
              ? `삭제 접수 · ${receipt.operation_id} · 완료 확인 대기`
              : '삭제 접수 여부를 확인할 수 없습니다. 다시 보내기 전에 기록을 확인하세요.'}
          </div>`
        })}
        ${readError !== null && html`
          <div className="ap-error" role="alert">
            ${inventory ? `마지막 기록 · 갱신 실패: ${readError}` : readError}
          </div>
        `}
        ${inventory?.configurationErrors.map((error, index) => html`
          <div className="ap-error" role="alert" key=${`configuration:${index}`}>설정 삭제 기록을 읽지 못했습니다: ${error}</div>
        `)}
        ${inventory?.errors.map((row) => html`
          <div className="ap-error" role="alert" key=${`error:${row.operationId}`} title=${row.operationId}>
            ${row.keeperName}: 삭제 기록을 읽지 못했습니다. ${row.error}
          </div>
        `)}
        ${inventory && inventory.operations.length > 0 && html`
          <ul className="kp-deletions-list">
            ${inventory.operations.map((operation) => html`
              <li
                key=${operation.operationId}
                className="kp-deletions-row"
                data-operation=${operation.operationId}
                data-completed=${operation.completed ? 'true' : 'false'}
                title=${operation.operationId}
              >
                <span className="kp-deletions-name">${operation.keeperName}</span>
                <span className="kp-roster-sub">${operation.description}</span>
                ${operation.source && html`
                  <span className="kp-roster-sub kp-deletions-source" title=${operation.source.sha256}>${operation.source.path}</span>
                `}
                ${operation.canRetry && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled=${retrying !== null}
                    onClick=${() => void retry(operation)}
                  >
                    ${retrying === operation.operationId ? '재시도 중…' : '남은 정리 재시도'}
                  </button>
                `}
              </li>
            `)}
          </ul>
        `}
        <button type="button" className="btn-ghost" disabled=${retrying !== null} onClick=${() => void load()}>
          다시 불러오기
        </button>
      </div>
    </details>
  `
}
