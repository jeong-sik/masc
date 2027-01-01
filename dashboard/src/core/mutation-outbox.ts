/**
 * Tier-2 Honest Mutation Outbox for shared, side-effecting writes:
 * Approvals / Gate decisions, Tasks, Goals, Schedules, and Board Pin.
 *
 * Safety invariants:
 * - Idempotent request fingerprint keyed by `accountKey` + `sessionEpoch` +
 *   `domain` + `actionKind` + `targetId` + normalized payload digest so rapid
 *   double-clicks or concurrent triggers never double-submit while in flight.
 * - Target-level concurrency lock prevents conflicting concurrent writes on the
 *   same entity (`domain` + `targetId`) within the active session.
 * - Closed honest state machine:
 *   `in_flight` -> `confirmed` | `rejected` (confirmed 4xx / typed business
 *   refusal) | `reconciling` (network drop / timeout / 5xx / unreadable reply).
 * - ABSOLUTE SAFETY INVARIANT: NEVER auto-resend approvals or side-effecting
 *   mutations on reconnect. On reconnect or unknown outcome, entries stay in
 *   explicit `reconciling` state and require authoritative server re-read or
 *   explicit user confirmation (`confirmRetry: true`) before any retry.
 * - Strict account, role, workspace, and `sessionEpoch` isolation: switching
 *   accounts, changing roles/permissions/workspaces, or bumping `sessionEpoch`
 *   immediately drops prior session entries and ignores late settlements so
 *   Account B never sees or reconciles Account A's pending writes.
 */

import { batch, computed, signal, type ReadonlySignal } from '@preact/signals-react'
import { err, type Result } from '../lib/result'
import {
  activeWorkspaceId,
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  workspaceTargets,
  type AuthSession,
} from './auth'
import { SERVER_BOOTING_CODE } from './server-boot'
import { currentPermissionRevision, permissionRevision, type ApiError } from './transport'

export type OutboxMutationDomain =
  | 'approval'
  | 'task'
  | 'goal'
  | 'schedule'
  | 'board_pin'

export type OutboxEntryState =
  | { readonly kind: 'in_flight' }
  | { readonly kind: 'confirmed'; readonly confirmedAt: number }
  | {
      readonly kind: 'rejected'
      readonly error: ApiError
      readonly rejectedAt: number
    }
  | {
      readonly kind: 'reconciling'
      readonly error: ApiError
      readonly uncertainAt: number
      /** Records that transport reconnect was observed while this write was
       *  still reconciling; the outbox NEVER auto-resends on reconnect. */
      readonly reconnectObserved: boolean
    }

export interface OutboxEntry {
  readonly fingerprint: string
  readonly targetKey: string
  readonly accountKey: string
  readonly sessionEpoch: number
  readonly domain: OutboxMutationDomain
  readonly actionKind: string
  readonly targetId: string
  readonly payloadDigest: string
  readonly expectedRevision: string | null
  readonly state: OutboxEntryState
  readonly startedAt: number
  readonly updatedAt: number
  readonly attempts: number
}

export type OutboxSuccessClassification =
  | 'confirmed'
  | { readonly kind: 'rejected'; readonly error: ApiError }
  | { readonly kind: 'reconciling'; readonly error: ApiError }

export type OutboxErrorClassification = 'rejected' | 'reconciling'

export type OutboxReconcileResolution = 'confirmed' | 'not_applied' | 'superseded'

export interface OutboxSubmitRequest<T = unknown> {
  readonly domain: OutboxMutationDomain
  readonly actionKind: string
  readonly targetId: string
  readonly payload?: unknown
  readonly expectedRevision?: string | null
  /** Explicit user confirmation to send a fresh write even though this target
   *  has an unresolved `reconciling` entry. Default `false` (blocks until
   *  authoritative server re-read reconciles the target). */
  readonly confirmRetry?: boolean
  readonly classifySuccess?: (value: T) => OutboxSuccessClassification
  readonly classifyError?: (error: ApiError) => OutboxErrorClassification
}

export type OutboxSubmitOutcome<T> =
  | {
      readonly ok: true
      readonly value: T
      readonly entry: OutboxEntry
      readonly deduplicated: boolean
    }
  | {
      readonly ok: false
      readonly outcome:
        | 'rejected'
        | 'reconciling'
        | 'blocked_in_flight'
        | 'blocked_reconciling'
        | 'epoch_stale'
      readonly error: ApiError
      readonly entry: OutboxEntry | null
      readonly deduplicated: boolean
    }

const MAX_SETTLED_ENTRIES = 256

const EPOCH_STALE_ERROR: ApiError = Object.freeze({
  kind: 'epoch_stale',
  status: null,
  code: 'epoch_stale',
  message: '세션 또는 계정이 변경되어 요청을 중단했습니다.',
  retryable: false,
})

function canonicalizeValue(value: unknown, seen: WeakSet<object>): string {
  if (value === null || value === undefined) return 'null'
  if (typeof value === 'boolean') return value ? 'true' : 'false'
  if (typeof value === 'number') return Number.isFinite(value) ? JSON.stringify(value) : 'null'
  if (typeof value === 'string') return JSON.stringify(value)
  if (typeof value === 'bigint') return JSON.stringify(value.toString())
  if (typeof value !== 'object') return 'null'
  if (seen.has(value)) return '"[circular]"'
  seen.add(value)
  try {
    if (Array.isArray(value)) {
      const parts: string[] = []
      for (let i = 0; i < value.length; i += 1) {
        parts.push(canonicalizeValue(value[i], seen))
      }
      return `[${parts.join(',')}]`
    }
    if (value instanceof Date) {
      return Number.isFinite(value.getTime()) ? JSON.stringify(value.toISOString()) : 'null'
    }
    const rec = value as Record<string, unknown>
    const keys = Object.keys(rec).sort()
    const pairs: string[] = []
    for (let i = 0; i < keys.length; i += 1) {
      const k = keys[i]!
      const v = rec[k]
      if (v === undefined || typeof v === 'function' || typeof v === 'symbol') continue
      pairs.push(`${JSON.stringify(k)}:${canonicalizeValue(v, seen)}`)
    }
    return `{${pairs.join(',')}}`
  } finally {
    seen.delete(value)
  }
}

/** Deterministic canonical JSON serialization for payload fingerprinting. */
export function canonicalizePayload(value: unknown): string {
  return canonicalizeValue(value, new WeakSet())
}

/** Synchronous deterministic 64-bit dual FNV-1a hex digest so rapid double-clicks
 *  in the same synchronous turn collide immediately before any microtask. */
export function digestPayload(value: unknown): string {
  const text = canonicalizePayload(value)
  let h1 = 0x811c9dc5
  let h2 = 0x050c5d1f
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i)
    h1 ^= code
    h1 = Math.imul(h1, 0x01000193)
    h2 ^= code ^ ((i + 1) & 0xff)
    h2 = Math.imul(h2, 0x01000193)
  }
  return `${(h1 >>> 0).toString(16).padStart(8, '0')}${(h2 >>> 0).toString(16).padStart(8, '0')}`
}

function activeWorkspaceBaseUrl(): string {
  const activeId = activeWorkspaceId.peek()
  return workspaceTargets.peek().find((t) => t.id === activeId)?.baseUrl?.trim() ?? ''
}

/** Derives a strict isolation key for the active caller, role, permission revision, and workspace. */
export function currentOutboxAccountKey(
  session: AuthSession = authSession.peek(),
  workspaceId: string = activeWorkspaceId.peek(),
): string {
  const baseUrl = activeWorkspaceBaseUrl()
  const permRev = currentPermissionRevision()
  switch (session.kind) {
    case 'signed_in':
      return `signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}:${session.contentAccess ?? ''}:${baseUrl}:p=${permRev}`
    case 'account_changed':
      return `account_changed:${session.previousAccountId ?? ''}:${session.nextAccountId}:${workspaceId}:${baseUrl}:p=${permRev}`
    case 'access_denied':
      return `access_denied:${session.lastAccountId}:${workspaceId}:${baseUrl}:p=${permRev}`
    case 'probing':
    case 'signed_out':
    case 'unavailable':
      return `${session.kind}:${workspaceId}:${baseUrl}:p=${permRev}`
  }
}

export function buildOutboxTargetKey(parts: {
  readonly accountKey: string
  readonly sessionEpoch: number
  readonly domain: OutboxMutationDomain
  readonly targetId: string
}): string {
  return `${parts.accountKey}\0e=${parts.sessionEpoch}\0${parts.domain}\0${parts.targetId}`
}

export function buildOutboxFingerprint(parts: {
  readonly accountKey: string
  readonly sessionEpoch: number
  readonly domain: OutboxMutationDomain
  readonly actionKind: string
  readonly targetId: string
  readonly payloadDigest: string
}): string {
  return `${parts.accountKey}\0e=${parts.sessionEpoch}\0${parts.domain}\0${parts.actionKind}\0${parts.targetId}\0${parts.payloadDigest}`
}

/**
 * Classifies a transport `ApiError` into the honest Tier-2 outbox terminal/pending state:
 * - Confirmed pre-effect refusals (4xx except HTTP 408 timeout, plus known
 *   pre-effect 503 refusals `server_booting` and `tool_approval_review_pending`) -> `'rejected'`.
 * - Unknown outcomes (network drop, timeout, HTTP 408, generic 5xx, decode/unreadable
 *   body, abort) -> `'reconciling'`.
 * - Session boundary change -> `'epoch_stale'`.
 */
export function classifyOutboxApiError(error: ApiError): 'rejected' | 'reconciling' | 'epoch_stale' {
  switch (error.kind) {
    case 'epoch_stale':
      return 'epoch_stale'
    case 'unauthorized':
    case 'forbidden':
    case 'csrf_rejected':
    case 'not_found':
    case 'conflict_cas':
      return 'rejected'
    case 'validation':
      return error.status === 408 ? 'reconciling' : 'rejected'
    case 'server':
      if (
        error.code === SERVER_BOOTING_CODE
        || (error.status === 503 && error.code === 'tool_approval_review_pending')
      ) {
        return 'rejected'
      }
      return 'reconciling'
    case 'network':
    case 'timeout':
    case 'decode':
    case 'aborted':
      return 'reconciling'
  }
}

interface ActiveFlight {
  readonly fingerprint: string
  readonly targetKey: string
  readonly promise: Promise<OutboxSubmitOutcome<unknown>>
}

export class MutationOutbox {
  private readonly now: () => number
  private readonly entriesSignal = signal<readonly OutboxEntry[]>([])
  private readonly entriesByFingerprint = new Map<string, OutboxEntry>()
  private readonly inFlightByFingerprint = new Map<string, ActiveFlight>()
  private readonly inFlightByTarget = new Map<string, ActiveFlight>()
  private readonly unsubs: Array<() => void> = []
  private scopeGen = 0
  private lastEpoch = sessionEpoch.peek()
  private lastCommittedSession: AuthSession = authSession.peek()
  private lastAccountKey = currentOutboxAccountKey(this.lastCommittedSession)

  readonly entries: ReadonlySignal<readonly OutboxEntry[]>
  readonly reconcilingEntries: ReadonlySignal<readonly OutboxEntry[]>
  readonly inFlightEntries: ReadonlySignal<readonly OutboxEntry[]>

  constructor(now: () => number = () => Date.now()) {
    this.now = now
    this.entries = computed(() => this.entriesSignal.value)
    this.reconcilingEntries = computed(() =>
      this.entriesSignal.value.filter((entry) => entry.state.kind === 'reconciling'),
    )
    this.inFlightEntries = computed(() =>
      this.entriesSignal.value.filter((entry) => entry.state.kind === 'in_flight'),
    )

    let epochInit = false
    this.unsubs.push(
      sessionEpoch.subscribe((epoch) => {
        if (!epochInit) {
          epochInit = true
          this.lastEpoch = epoch
          return
        }
        if (epoch !== this.lastEpoch) {
          this.lastEpoch = epoch
          this.lastCommittedSession = authSession.peek()
          this.lastAccountKey = currentOutboxAccountKey(this.lastCommittedSession)
          this.resetScope()
        }
      }),
    )

    let authInit = false
    this.unsubs.push(
      authSession.subscribe((session) => {
        if (!authInit) {
          authInit = true
          this.lastCommittedSession = session
          this.lastAccountKey = currentOutboxAccountKey(session)
          return
        }
        // Preserve active reconciling/in-flight guards across transient
        // same-epoch 503 probes (`signed_in -> unavailable`). Any subsequent
        // caller/role/workspace change, sign-out, access denial, or epoch bump
        // drops all prior entries immediately.
        if (
          session.kind === 'unavailable'
          && sessionEpoch.peek() === this.lastEpoch
          && this.lastCommittedSession.kind === 'signed_in'
        ) {
          return
        }
        this.lastCommittedSession = session
        const nextAccountKey = currentOutboxAccountKey(session)
        if (nextAccountKey !== this.lastAccountKey || session.kind === 'probing') {
          this.lastAccountKey = nextAccountKey
          this.resetScope()
        }
      }),
    )

    let workspaceInit = false
    this.unsubs.push(
      activeWorkspaceId.subscribe(() => {
        if (!workspaceInit) {
          workspaceInit = true
          this.lastAccountKey = this.effectiveAccountKey()
          return
        }
        const nextAccountKey = this.effectiveAccountKey()
        if (nextAccountKey !== this.lastAccountKey) {
          this.lastAccountKey = nextAccountKey
          this.resetScope()
        }
      }),
    )

    let targetsInit = false
    this.unsubs.push(
      workspaceTargets.subscribe(() => {
        if (!targetsInit) {
          targetsInit = true
          this.lastAccountKey = this.effectiveAccountKey()
          return
        }
        const nextAccountKey = this.effectiveAccountKey()
        if (nextAccountKey !== this.lastAccountKey) {
          this.lastAccountKey = nextAccountKey
          this.resetScope()
        }
      }),
    )

    let permInit = false
    this.unsubs.push(
      permissionRevision.subscribe(() => {
        if (!permInit) {
          permInit = true
          this.lastAccountKey = this.effectiveAccountKey()
          return
        }
        this.lastAccountKey = this.effectiveAccountKey()
        this.resetScope()
      }),
    )
  }

  private effectiveSession(session: AuthSession = authSession.peek()): AuthSession {
    if (
      session.kind === 'unavailable'
      && sessionEpoch.peek() === this.lastEpoch
      && this.lastCommittedSession.kind === 'signed_in'
    ) {
      return this.lastCommittedSession
    }
    return session
  }

  private effectiveAccountKey(): string {
    return currentOutboxAccountKey(this.effectiveSession())
  }

  private resetScope(): void {
    this.scopeGen += 1
    this.inFlightByFingerprint.clear()
    this.inFlightByTarget.clear()
    if (this.entriesByFingerprint.size === 0 && this.entriesSignal.peek().length === 0) return
    this.entriesByFingerprint.clear()
    this.entriesSignal.value = []
  }

  private syncScope(): { readonly epoch: number; readonly accountKey: string; readonly scopeGen: number } {
    const epoch = currentSessionEpoch()
    const rawSession = authSession.peek()
    if (
      epoch !== this.lastEpoch
      || !(rawSession.kind === 'unavailable' && this.lastCommittedSession.kind === 'signed_in')
    ) {
      this.lastCommittedSession = rawSession
    }
    const accountKey = currentOutboxAccountKey(this.lastCommittedSession)
    if (epoch !== this.lastEpoch || accountKey !== this.lastAccountKey) {
      this.lastEpoch = epoch
      this.lastAccountKey = accountKey
      this.resetScope()
    }
    return { epoch, accountKey, scopeGen: this.scopeGen }
  }

  private isScopeCurrent(epoch: number, accountKey: string, scopeGen: number): boolean {
    return (
      this.scopeGen === scopeGen
      && isEpochCurrent(epoch)
      && this.effectiveAccountKey() === accountKey
    )
  }

  private publishEntries(): void {
    if (this.entriesByFingerprint.size > MAX_SETTLED_ENTRIES) {
      for (const [key, entry] of this.entriesByFingerprint) {
        if (this.entriesByFingerprint.size <= MAX_SETTLED_ENTRIES) break
        if (entry.state.kind === 'confirmed' || entry.state.kind === 'rejected') {
          this.entriesByFingerprint.delete(key)
        }
      }
    }
    this.entriesSignal.value = Object.freeze([...this.entriesByFingerprint.values()])
  }

  private putEntry(entry: OutboxEntry): void {
    this.entriesByFingerprint.delete(entry.fingerprint)
    this.entriesByFingerprint.set(entry.fingerprint, entry)
    this.publishEntries()
  }

  private findReconcilingForTarget(targetKey: string): OutboxEntry | null {
    for (const entry of this.entriesByFingerprint.values()) {
      if (entry.targetKey === targetKey && entry.state.kind === 'reconciling') {
        return entry
      }
    }
    return null
  }

  /**
   * Submits a Tier-2 mutation through the honest outbox state machine.
   *
   * - Rapid duplicate clicks (identical fingerprint while `in_flight`) coalesce
   *   onto the existing in-flight execution (`deduplicated: true`) so zero
   *   duplicate HTTP requests are sent.
   * - Concurrent conflicting writes targeting the same entity while another
   *   write is `in_flight` fail closed (`blocked_in_flight`).
   * - Any write on a target with an unresolved `reconciling` entry fails closed
   *   (`blocked_reconciling`) unless the target has been reconciled via
   *   authoritative server re-read or the caller supplies `confirmRetry: true`.
   */
  submit<T>(
    request: OutboxSubmitRequest<T>,
    execute: () => Promise<Result<T, ApiError>>,
  ): Promise<OutboxSubmitOutcome<T>> {
    const { epoch: startEpoch, accountKey, scopeGen: startScopeGen } = this.syncScope()
    const payloadDigest = digestPayload(request.payload ?? null)
    const targetKey = buildOutboxTargetKey({
      accountKey,
      sessionEpoch: startEpoch,
      domain: request.domain,
      targetId: request.targetId,
    })
    const fingerprint = buildOutboxFingerprint({
      accountKey,
      sessionEpoch: startEpoch,
      domain: request.domain,
      actionKind: request.actionKind,
      targetId: request.targetId,
      payloadDigest,
    })

    // 1. Exact duplicate click while in flight: join existing flight (0 duplicate writes).
    const sameFlight = this.inFlightByFingerprint.get(fingerprint)
    if (sameFlight !== undefined) {
      return (sameFlight.promise as Promise<OutboxSubmitOutcome<T>>).then((outcome) => ({
        ...outcome,
        deduplicated: true,
      }))
    }

    // 2. Different mutation on the exact same target while in flight: block conflicting write.
    const conflictingFlight = this.inFlightByTarget.get(targetKey)
    if (conflictingFlight !== undefined) {
      const existing = this.entriesByFingerprint.get(conflictingFlight.fingerprint) ?? null
      return Promise.resolve({
        ok: false,
        outcome: 'blocked_in_flight',
        error: {
          kind: 'conflict_cas',
          status: null,
          code: 'outbox_target_in_flight',
          message: '이 항목에 대해 이미 처리 중인 요청이 있습니다.',
          retryable: false,
        },
        entry: existing,
        deduplicated: false,
      })
    }

    // 3. Reconciling guard: block unconfirmed retry until server re-read or explicit confirmation.
    const reconciling = this.findReconcilingForTarget(targetKey)
    if (reconciling !== null) {
      if (request.confirmRetry !== true) {
        return Promise.resolve({
          ok: false,
          outcome: 'blocked_reconciling',
          error: {
            kind: 'conflict_cas',
            status: null,
            code: 'outbox_reconciling',
            message: '이전 요청 결과를 확인하는 중입니다. 최신 서버 상태를 확인한 뒤 다시 시도하세요.',
            retryable: false,
          },
          entry: reconciling,
          deduplicated: false,
        })
      }
      // Explicit user confirmation retires the prior reconciling entry before the new attempt.
      this.entriesByFingerprint.delete(reconciling.fingerprint)
    }

    const previous = this.entriesByFingerprint.get(fingerprint)
    const startedAt = this.now()
    const inFlightEntry: OutboxEntry = {
      fingerprint,
      targetKey,
      accountKey,
      sessionEpoch: startEpoch,
      domain: request.domain,
      actionKind: request.actionKind,
      targetId: request.targetId,
      payloadDigest,
      expectedRevision: request.expectedRevision ?? null,
      state: { kind: 'in_flight' },
      startedAt,
      updatedAt: startedAt,
      attempts: (previous?.attempts ?? 0) + 1,
    }

    let flight!: ActiveFlight
    const promise = (async (): Promise<OutboxSubmitOutcome<T>> => {
      try {
        let result: Result<T, ApiError>
        try {
          result = await execute()
        } catch (cause) {
          result = err({
            kind: 'network',
            status: null,
            code: 'mutation_threw',
            message: cause instanceof Error ? cause.message : String(cause),
            retryable: true,
            cause,
          })
        }

        if (!this.isScopeCurrent(startEpoch, accountKey, startScopeGen)) {
          return {
            ok: false,
            outcome: 'epoch_stale',
            error: EPOCH_STALE_ERROR,
            entry: null,
            deduplicated: false,
          }
        }

        const settledAt = this.now()
        if (result.ok) {
          const classified = request.classifySuccess ? request.classifySuccess(result.value) : 'confirmed'
          if (classified === 'confirmed') {
            const confirmedEntry: OutboxEntry = {
              ...inFlightEntry,
              state: { kind: 'confirmed', confirmedAt: settledAt },
              updatedAt: settledAt,
            }
            this.putEntry(confirmedEntry)
            return { ok: true, value: result.value, entry: confirmedEntry, deduplicated: false }
          }
          if (classified.kind === 'rejected') {
            const rejectedEntry: OutboxEntry = {
              ...inFlightEntry,
              state: { kind: 'rejected', error: classified.error, rejectedAt: settledAt },
              updatedAt: settledAt,
            }
            this.putEntry(rejectedEntry)
            return {
              ok: false,
              outcome: 'rejected',
              error: classified.error,
              entry: rejectedEntry,
              deduplicated: false,
            }
          }
          const reconcilingEntry: OutboxEntry = {
            ...inFlightEntry,
            state: {
              kind: 'reconciling',
              error: classified.error,
              uncertainAt: settledAt,
              reconnectObserved: false,
            },
            updatedAt: settledAt,
          }
          this.putEntry(reconcilingEntry)
          return {
            ok: false,
            outcome: 'reconciling',
            error: classified.error,
            entry: reconcilingEntry,
            deduplicated: false,
          }
        }

        const baseClass = classifyOutboxApiError(result.error)
        if (baseClass === 'epoch_stale') {
          this.entriesByFingerprint.delete(fingerprint)
          this.publishEntries()
          return {
            ok: false,
            outcome: 'epoch_stale',
            error: result.error,
            entry: null,
            deduplicated: false,
          }
        }

        const finalClass = request.classifyError ? request.classifyError(result.error) : baseClass
        if (finalClass === 'rejected') {
          const rejectedEntry: OutboxEntry = {
            ...inFlightEntry,
            state: { kind: 'rejected', error: result.error, rejectedAt: settledAt },
            updatedAt: settledAt,
          }
          this.putEntry(rejectedEntry)
          return {
            ok: false,
            outcome: 'rejected',
            error: result.error,
            entry: rejectedEntry,
            deduplicated: false,
          }
        }

        const reconcilingEntry: OutboxEntry = {
          ...inFlightEntry,
          state: {
            kind: 'reconciling',
            error: result.error,
            uncertainAt: settledAt,
            reconnectObserved: false,
          },
          updatedAt: settledAt,
        }
        this.putEntry(reconcilingEntry)
        return {
          ok: false,
          outcome: 'reconciling',
          error: result.error,
          entry: reconcilingEntry,
          deduplicated: false,
        }
      } finally {
        if (this.inFlightByFingerprint.get(fingerprint) === flight) {
          this.inFlightByFingerprint.delete(fingerprint)
        }
        if (this.inFlightByTarget.get(targetKey) === flight) {
          this.inFlightByTarget.delete(targetKey)
        }
      }
    })()

    flight = {
      fingerprint,
      targetKey,
      promise: promise as Promise<OutboxSubmitOutcome<unknown>>,
    }
    this.inFlightByFingerprint.set(fingerprint, flight)
    this.inFlightByTarget.set(targetKey, flight)
    this.putEntry(inFlightEntry)
    return promise
  }

  /**
   * Reconnect handler: NEVER auto-resends any pending or reconciling mutation.
   * Marks current-session `reconciling` entries with `reconnectObserved: true`
   * and optionally notifies a read-only reconciliation callback so views can
   * re-read authoritative server state.
   */
  handleReconnect(
    onNeedsAuthoritativeRead?: (entries: readonly OutboxEntry[]) => void,
  ): readonly OutboxEntry[] {
    this.syncScope()
    const ts = this.now()
    const reconciling: OutboxEntry[] = []
    let changed = false
    for (const [key, entry] of this.entriesByFingerprint) {
      if (entry.state.kind !== 'reconciling') continue
      const updated: OutboxEntry = entry.state.reconnectObserved
        ? entry
        : {
            ...entry,
            state: { ...entry.state, reconnectObserved: true },
            updatedAt: ts,
          }
      if (updated !== entry) {
        this.entriesByFingerprint.set(key, updated)
        changed = true
      }
      reconciling.push(updated)
    }
    if (changed) this.publishEntries()
    if (reconciling.length > 0) onNeedsAuthoritativeRead?.(reconciling)
    return reconciling
  }

  /** Subscribes to browser `online` events purely to flag reconciling entries
   *  for authoritative server re-read — NEVER auto-resends mutations. */
  installReconnectObserver(
    onNeedsAuthoritativeRead?: (entries: readonly OutboxEntry[]) => void,
  ): () => void {
    if (typeof window === 'undefined') return () => {}
    const onOnline = () => {
      this.handleReconnect(onNeedsAuthoritativeRead)
    }
    window.addEventListener('online', onOnline)
    return () => {
      window.removeEventListener('online', onOnline)
    }
  }

  /** Remember the exact attempts already in doubt before a read. Only an
   * accepted, fresh answer about those targets can permit an explicit retry.
   * Matching the immutable entry also distinguishes retries and reconnects
   * in the same clock tick, including a retry with an identical payload. */
  captureRead<K extends string>(domain: OutboxMutationDomain, actionKinds: readonly K[]): {
    readonly pending: boolean
    release: (kinds: readonly K[], targetIds: readonly string[], revision?: string) => number
  } {
    this.syncScope()
    const allowed = new Set<string>(actionKinds)
    const attempts = [...this.entriesByFingerprint.values()].filter(entry =>
      entry.domain === domain && allowed.has(entry.actionKind) && entry.state.kind === 'reconciling')
    return {
      pending: attempts.length > 0,
      release: (kinds, targetIds, revision) => {
        if (!attempts.length || !targetIds.length) return 0
        this.syncScope()
        const actions = new Set<string>(kinds)
        const targets = new Set(targetIds)
        let count = 0
        for (const entry of attempts) {
          if (!actions.has(entry.actionKind) || !targets.has(entry.targetId)) continue
          if (revision !== undefined && entry.expectedRevision !== revision) continue
          if (this.entriesByFingerprint.get(entry.fingerprint) !== entry) continue
          this.entriesByFingerprint.delete(entry.fingerprint)
          count += 1
        }
        if (count) this.publishEntries()
        return count
      },
    }
  }

  /** Resolves one `reconciling` entry after an authoritative server re-read. */
  reconcileEntry(fingerprint: string, resolution: OutboxReconcileResolution): boolean {
    this.syncScope()
    const entry = this.entriesByFingerprint.get(fingerprint)
    if (!entry || entry.state.kind !== 'reconciling') return false
    const ts = this.now()
    if (resolution === 'confirmed') {
      this.putEntry({
        ...entry,
        state: { kind: 'confirmed', confirmedAt: ts },
        updatedAt: ts,
      })
    } else {
      this.entriesByFingerprint.delete(fingerprint)
      this.publishEntries()
    }
    return true
  }

  /** Resolves all `reconciling` entries for a target after an authoritative read. */
  reconcileTarget(
    domain: OutboxMutationDomain,
    targetId: string,
    resolution: OutboxReconcileResolution,
  ): number {
    const { epoch, accountKey } = this.syncScope()
    const targetKey = buildOutboxTargetKey({ accountKey, sessionEpoch: epoch, domain, targetId })
    const ts = this.now()
    let count = 0
    batch(() => {
      for (const [key, entry] of [...this.entriesByFingerprint]) {
        if (entry.targetKey !== targetKey || entry.state.kind !== 'reconciling') continue
        count += 1
        if (resolution === 'confirmed') {
          this.entriesByFingerprint.set(key, {
            ...entry,
            state: { kind: 'confirmed', confirmedAt: ts },
            updatedAt: ts,
          })
        } else {
          this.entriesByFingerprint.delete(key)
        }
      }
      if (count > 0) this.publishEntries()
    })
    return count
  }

  /** Resolves matching `reconciling` entries for a domain after an authoritative list refresh.
   *  - Pass `actionKinds` to avoid clearing unrelated sources that share a domain.
   *  - Pass `readStartedAt` (epoch ms captured before the read started) so a
   *    read that began before a write became reconciling cannot clear it with
   *    pre-write data.
   *  - Pass `targetIds` when a read returned only a filtered or paginated slice. */
  reconcileDomain(
    domain: OutboxMutationDomain,
    resolution: OutboxReconcileResolution,
    options?: {
      readonly actionKinds?: readonly string[]
      readonly readStartedAt?: number
      readonly targetIds?: ReadonlySet<string> | readonly string[]
    },
  ): number {
    this.syncScope()
    const ts = this.now()
    const allowedKinds = options?.actionKinds ? new Set(options.actionKinds) : null
    const readStartedAt = options?.readStartedAt
    const allowedTargets =
      options?.targetIds === undefined
        ? null
        : options.targetIds instanceof Set
          ? options.targetIds
          : new Set(options.targetIds)
    let count = 0
    batch(() => {
      for (const [key, entry] of [...this.entriesByFingerprint]) {
        if (entry.domain !== domain || entry.state.kind !== 'reconciling') continue
        if (allowedKinds !== null && !allowedKinds.has(entry.actionKind)) continue
        if (readStartedAt !== undefined && entry.updatedAt > readStartedAt) continue
        if (allowedTargets !== null && !allowedTargets.has(entry.targetId)) continue
        count += 1
        if (resolution === 'confirmed') {
          this.entriesByFingerprint.set(key, {
            ...entry,
            state: { kind: 'confirmed', confirmedAt: ts },
            updatedAt: ts,
          })
        } else {
          this.entriesByFingerprint.delete(key)
        }
      }
      if (count > 0) this.publishEntries()
    })
    return count
  }

  /**
   * Reconciles a target using an authoritative observed revision token (e.g.
   * Board post `pinned` state, Schedule `instanceId`, Goal `criterionRevision`,
   * Gate `sequence:inputHash`).
   * Pass `readStartedAt` (epoch ms captured before the read started) so a slow
   * pre-write read arriving late cannot unlock a reconciling entry.
   */
  reconcileByObservedRevision(
    domain: OutboxMutationDomain,
    targetId: string,
    observedRevision: string,
    opts?: { readonly authoritativeRead?: boolean; readonly readStartedAt?: number },
  ): 'unchanged' | 'confirmed_moved' | 'cleared_not_applied' {
    const { epoch, accountKey } = this.syncScope()
    const targetKey = buildOutboxTargetKey({ accountKey, sessionEpoch: epoch, domain, targetId })
    const entry = this.findReconcilingForTarget(targetKey)
    if (entry === null) return 'unchanged'
    if (opts?.readStartedAt !== undefined && entry.updatedAt > opts.readStartedAt) {
      return 'unchanged'
    }
    if (entry.expectedRevision !== null && observedRevision !== entry.expectedRevision) {
      this.reconcileEntry(entry.fingerprint, 'confirmed')
      return 'confirmed_moved'
    }
    if (opts?.authoritativeRead === true) {
      this.reconcileEntry(entry.fingerprint, 'not_applied')
      return 'cleared_not_applied'
    }
    return 'unchanged'
  }

  getEntry(fingerprint: string): OutboxEntry | null {
    this.syncScope()
    return this.entriesByFingerprint.get(fingerprint) ?? null
  }

  entryForTarget(domain: OutboxMutationDomain, targetId: string): OutboxEntry | null {
    const { epoch, accountKey } = this.syncScope()
    const targetKey = buildOutboxTargetKey({ accountKey, sessionEpoch: epoch, domain, targetId })
    let best: OutboxEntry | null = null
    for (const entry of this.entriesByFingerprint.values()) {
      if (entry.targetKey !== targetKey) continue
      if (entry.state.kind === 'in_flight') return entry
      if (entry.state.kind === 'reconciling') {
        best = entry
        continue
      }
      if (best === null || (best.state.kind !== 'reconciling' && entry.updatedAt >= best.updatedAt)) {
        best = entry
      }
    }
    return best
  }

  isTargetInFlight(domain: OutboxMutationDomain, targetId: string): boolean {
    const { epoch, accountKey } = this.syncScope()
    const targetKey = buildOutboxTargetKey({ accountKey, sessionEpoch: epoch, domain, targetId })
    return this.inFlightByTarget.has(targetKey)
  }

  isTargetReconciling(domain: OutboxMutationDomain, targetId: string): boolean {
    const { epoch, accountKey } = this.syncScope()
    const targetKey = buildOutboxTargetKey({ accountKey, sessionEpoch: epoch, domain, targetId })
    return this.findReconcilingForTarget(targetKey) !== null
  }

  hasReconciling(domain?: OutboxMutationDomain): boolean {
    this.syncScope()
    for (const entry of this.entriesByFingerprint.values()) {
      if (entry.state.kind === 'reconciling' && (domain === undefined || entry.domain === domain)) {
        return true
      }
    }
    return false
  }

  clearAll(): void {
    this.resetScope()
  }

  dispose(): void {
    this.resetScope()
    for (const unsub of this.unsubs) unsub()
    this.unsubs.length = 0
  }
}

export const mutationOutbox = new MutationOutbox()

/** Convenience adapter for `Result<T, ApiError>` mutation functions. */
export async function runOutboxMutation<T>(
  request: OutboxSubmitRequest<T>,
  execute: () => Promise<Result<T, ApiError>>,
  outbox: MutationOutbox = mutationOutbox,
): Promise<Result<T, ApiError>> {
  const outcome = await outbox.submit(request, execute)
  return outcome.ok ? { ok: true, value: outcome.value } : err(outcome.error)
}
