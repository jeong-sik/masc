import { html } from 'htm/preact'
import { useEffect, useId, useRef, useState } from 'preact/hooks'
import { KeeperBadge } from '../../components/keeper-badge'
import { apiGet, type ApiError } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'

const STATUS_LABELS = {
  Queued: '대기 중',
  Running: '처리 중',
  Succeeded: '완료',
  Failed: '실패',
  Cancelled: '취소됨',
} as const

type RequestState = keyof typeof STATUS_LABELS
type Cursor = string | null
export type DirectRequestAccess = 'available' | 'shared' | 'unavailable'
export type DirectRequestPair = readonly [string, string]

type PeerResult =
  | { readonly kind: 'loaded'; readonly keepers: readonly string[] }
  | { readonly kind: 'failed'; readonly error: ApiError }

interface DirectRequest {
  readonly operationId: string
  readonly state: RequestState
  readonly createdAt: Date
  readonly settledAt: Date | null
}

interface RequestPage {
  readonly requests: readonly DirectRequest[]
  readonly next: Cursor
}

type PageResult =
  | { readonly kind: 'loaded'; readonly page: RequestPage }
  | { readonly kind: 'failed'; readonly error: ApiError }

interface PageAddress {
  readonly cursors: readonly Cursor[]
  readonly hasPaged: boolean
}

const DAY = new Intl.DateTimeFormat('ko-KR', {
  year: 'numeric', month: 'short', day: 'numeric', weekday: 'short',
})
const TIME = new Intl.DateTimeFormat('ko-KR', {
  hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
})
const ABSOLUTE_TIME = new Intl.DateTimeFormat('ko-KR', {
  year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit',
  second: '2-digit', hourCycle: 'h23', timeZoneName: 'short',
})

function dateFromSeconds(value: unknown): Date {
  if (typeof value !== 'number') throw new Error('Direct request timestamp must be Unix seconds')
  const date = new Date(value * 1000)
  if (!Number.isFinite(date.getTime())) throw new Error('Direct request timestamp is invalid')
  return date
}

function isRequestState(value: unknown): value is RequestState {
  return typeof value === 'string' && Object.hasOwn(STATUS_LABELS, value)
}

function decodePage(raw: unknown, receiver: string, peer: string, visited: readonly Cursor[]): RequestPage {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_direct_requests.v1'
    || raw.receiver !== receiver || raw.peer !== peer || !Array.isArray(raw.requests)) {
    throw new Error('Direct requests response does not match the selected Keepers')
  }
  const next = raw.next_cursor
  if (next !== null && (typeof next !== 'string' || next.trim() === '' || visited.includes(next))) {
    throw new Error('Direct requests cursor is invalid')
  }
  const ids = new Set<string>()
  const requests = raw.requests.map((record: unknown): DirectRequest => {
    if (!isRecord(record) || !isRequestState(record.state)) throw new Error('Direct request state is invalid')
    const operationId = record.operation_id
    if (typeof operationId !== 'string' || operationId.trim() === '' || ids.has(operationId)) {
      throw new Error('Direct request operation identity is invalid')
    }
    ids.add(operationId)
    const settledAt = record.settled_at === null ? null : dateFromSeconds(record.settled_at)
    const active = record.state === 'Queued' || record.state === 'Running'
    if ((settledAt === null) !== active) throw new Error('Direct request settlement does not match its state')
    return {
      operationId,
      state: record.state,
      createdAt: dateFromSeconds(record.created_at),
      settledAt,
    }
  })
  return { requests, next }
}

function Timestamp({ date, absolute = false }: { readonly date: Date; readonly absolute?: boolean }) {
  const iso = date.toISOString()
  return html`<time dateTime=${iso} title=${iso}>${(absolute ? ABSOLUTE_TIME : TIME).format(date)}</time>`
}

function RequestRecords({ requests, sender, receiver }: {
  readonly requests: readonly DirectRequest[]
  readonly sender: string
  readonly receiver: string
}) {
  const groupId = useId()
  let currentDay = ''
  return html`
    <ol class="wk-direct-list" aria-label="직접 요청 기록">
      ${requests.map((request) => {
        const day = DAY.format(request.createdAt)
        const startsDay = currentDay !== day
        currentDay = day
        return html`
          <li key=${request.operationId} class="wk-direct-record">
            ${startsDay && html`<h4>${day}</h4>`}
            <details name=${groupId} class="wk-direct-request">
              <summary class="wk-direct-entry">
                <span class="wk-direct-time"><${Timestamp} date=${request.createdAt} /></span>
                <strong class="wk-direct-state" data-state=${request.state}>${STATUS_LABELS[request.state]}</strong>
              </summary>
              <dl class="wk-direct-detail">
                <dt>보낸 Keeper</dt><dd>${sender}</dd>
                <dt>받은 Keeper</dt><dd>${receiver}</dd>
                <dt>접수 시각</dt><dd><${Timestamp} absolute date=${request.createdAt} /></dd>
                <dt>종료 시각</dt><dd>${request.settledAt
                  ? html`<${Timestamp} absolute date=${request.settledAt} />`
                  : '아직 종료되지 않음'}</dd>
                <dt>요청 ID</dt><dd><code>${request.operationId}</code></dd>
              </dl>
            </details>
          </li>`
      })}
    </ol>
  `
}

function messageForError(error: ApiError): string {
  switch (error.kind) {
    case 'unauthorized': return '로그인이 필요합니다.'
    case 'forbidden': return '두 Keeper의 비공개 요청 기록을 함께 열람할 권한이 없습니다.'
    case 'not_found': return '이 서버에서 직접 요청 기록을 열 수 없습니다.'
    case 'decode': return '서버의 요청 기록 형식을 확인할 수 없습니다.'
    default: return '직접 요청 기록을 불러오지 못했습니다.'
  }
}

function decodePeers(raw: unknown): readonly string[] {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_direct_request_peers.v1' || !Array.isArray(raw.keepers)) {
    throw new Error('Invalid Keeper direct request peers response')
  }
  const names = new Set<string>()
  for (const name of raw.keepers as unknown[]) {
    if (typeof name !== 'string' || name === '' || name !== name.trim() || names.has(name)) {
      throw new Error('Invalid Keeper name in direct request peers')
    }
    names.add(name)
  }
  return [...names]
}

function unavailableMessage(access: DirectRequestAccess): string {
  return access === 'shared' ? '공유 조회 세션에서는 직접 요청 기록을 열 수 없습니다.' :
    '현재 세션에서 직접 요청 기록을 열 수 없습니다.'
}

function DirectRequestPeerPicker({ pair, onChange, refreshVersion }: {
  readonly pair: DirectRequestPair
  readonly onChange: (pair: DirectRequestPair) => void
  readonly refreshVersion: number
}) {
  const resultRegion = useRef<HTMLDivElement>(null)
  const [attempt, setAttempt] = useState(0)
  const [result, setResult] = useState<PeerResult | null>(null)

  useEffect(() => {
    const abort = new AbortController()
    void apiGet('/api/v1/keeper-relationships/direct-request-peers', {
      cache: 'no-store',
      decode: decodePeers,
      signal: abort.signal,
    }).then((response) => {
      if (abort.signal.aborted) return
      setResult(response.ok ? { kind: 'loaded', keepers: response.value } :
        { kind: 'failed', error: response.error })
    })
    return () => abort.abort()
  }, [attempt, refreshVersion])

  if (result === null) return html`<div ref=${resultRegion} tabIndex="-1">
    <p class="wk-direct-message" role="status">조회할 수 있는 Keeper 목록을 불러오는 중…</p>
  </div>`

  if (result.kind === 'failed') return html`<div ref=${resultRegion} tabIndex="-1">
    <p class="wk-direct-message" role="status">${result.error.kind === 'forbidden'
      ? unavailableMessage('unavailable') : '직접 요청에 사용할 Keeper 목록을 불러오지 못했습니다.'}</p>
    ${result.error.retryable && html`<button type="button" class="mg-zoom-btn wk-direct-retry"
      onClick=${() => {
        resultRegion.current?.focus({ preventScroll: true })
        setResult(null)
        setAttempt(attempt + 1)
      }}>Keeper 목록 다시 불러오기</button>`}
  </div>`

  if (result.keepers.length < 2) return html`<p class="wk-direct-message" role="status">
    직접 요청을 비교하려면 조회 권한이 있는 Keeper가 두 명 이상 필요합니다.
  </p>`

  const allowed = new Set(result.keepers)
  const first = allowed.has(pair[0]) ? pair[0] : ''
  const second = allowed.has(pair[1]) ? pair[1] : ''
  return html`
    <div class="wk-comparison-pair wk-direct-pair">
      ${([first, second] as const).map((value, index) => html`
        <label key=${index}>
          <span>${index === 0 ? '첫 번째 Keeper' : '두 번째 Keeper'}</span>
          <select value=${value} onChange=${(event: Event) => {
            const next = (event.currentTarget as HTMLSelectElement).value
            onChange(index === 0 ? [next, second] : [first, next])
          }}>
            <option value="">Keeper 선택</option>
            ${result.keepers.map((name) => html`<option key=${name} value=${name}
              disabled=${name === (index === 0 ? second : first)}>${name}</option>`)}
          </select>
        </label>
      `)}
    </div>
    ${first && second && first !== second && html`
      <${WorldMemoryDirectRequests} key=${JSON.stringify([first, second])} pair=${[first, second]}
        access="available" refreshVersion=${refreshVersion} />
    `}
  `
}

export function WorldMemoryDirectRequestComparison({ access, pair, onChange, refreshVersion }: {
  readonly access: DirectRequestAccess
  readonly pair: DirectRequestPair
  readonly onChange: (pair: DirectRequestPair) => void
  readonly refreshVersion: number
}) {
  return html`<section class="wk-direct" aria-label="두 Keeper의 비공개 직접 요청">
    ${access === 'available' ? html`<${DirectRequestPeerPicker} pair=${pair} onChange=${onChange} refreshVersion=${refreshVersion} />` :
      html`<p class="wk-direct-message" role="status">${unavailableMessage(access)}</p>`}
  </section>`
}

function DirectRequestHistory({ sender, receiver, refreshVersion }: {
  readonly sender: string
  readonly receiver: string
  readonly refreshVersion: number
}) {
  const results = useRef<HTMLDivElement>(null)
  const [address, setAddress] = useState<PageAddress>(() => ({ cursors: [null], hasPaged: false }))
  const [settled, setSettled] = useState<{
    readonly address: PageAddress
    readonly refreshVersion: number
    readonly result: PageResult
  } | null>(null)
  const current = settled?.address === address ? settled.result : null
  const reading = current === null || settled?.refreshVersion !== refreshVersion
  const hasPrevious = address.cursors.length > 1
  const next = current?.kind === 'loaded' ? current.page.next : null

  useEffect(() => {
    const abort = new AbortController()
    const query = new URLSearchParams({ peer: sender })
    const cursor = address.cursors.at(-1)
    if (cursor != null) query.set('cursor', cursor)
    void apiGet(`/api/v1/keepers/${encodeURIComponent(receiver)}/chat/direct-requests?${query}`, {
      cache: 'no-store',
      signal: abort.signal,
      decode: (raw) => decodePage(raw, receiver, sender, address.cursors),
    }).then((result) => {
      if (!abort.signal.aborted) {
        setSettled({
          address,
          refreshVersion,
          result: result.ok ? { kind: 'loaded', page: result.value } : { kind: 'failed', error: result.error },
        })
      }
    })
    return () => abort.abort()
  }, [address, receiver, sender, refreshVersion])

  const error = current?.kind === 'failed' ? current.error : null
  return html`
    <div class="wk-direct-history">
      <div ref=${results} tabIndex="-1" role="group" aria-label="직접 요청 기록 결과" aria-busy=${reading}>
        ${current === null
          ? html`<p class="wk-direct-message" role="status">직접 요청 기록을 불러오는 중…</p>`
          : current.kind === 'failed'
            ? html`<p class="wk-direct-message" role="status">${messageForError(current.error)}</p>`
            : current.page.requests.length === 0
              ? html`<p class="wk-direct-message" role="status">${hasPrevious || next !== null
                ? '이 페이지에 표시할 요청이 없습니다.'
                : '이 방향으로 기록된 직접 요청이 없습니다.'}</p>`
              : html`<${RequestRecords} requests=${current.page.requests} sender=${sender} receiver=${receiver} />`}
      </div>
      ${(address.hasPaged || next !== null || error?.retryable) && html`
        <nav class="wk-comparison-pages wk-direct-pages" aria-label="직접 요청 기록 페이지">
          ${error?.retryable && html`
            <button type="button" class="mg-zoom-btn" onClick=${() => {
              results.current?.focus({ preventScroll: true })
              setAddress({ ...address })
            }}>다시 불러오기</button>`}
          <button type="button" class="mg-zoom-btn" aria-disabled=${!hasPrevious}
            onClick=${() => { if (hasPrevious) setAddress({ cursors: address.cursors.slice(0, -1), hasPaged: true }) }}>더 최근</button>
          <span aria-live="polite">${address.cursors.length}페이지</span>
          <button type="button" class="mg-zoom-btn" aria-disabled=${next === null}
            onClick=${() => { if (next !== null) setAddress({ cursors: [...address.cursors, next], hasPaged: true }) }}>더 이전</button>
        </nav>`}
    </div>`
}

export function WorldMemoryDirectRequests({ pair, access, refreshVersion }: {
  readonly pair: DirectRequestPair
  readonly access: DirectRequestAccess
  readonly refreshVersion: number
}) {
  const [direction, setDirection] = useState<0 | 1>(0)
  const sender = pair[direction]
  const receiver = pair[direction === 0 ? 1 : 0]
  return html`
    <div class="wk-direct-content">
      ${access === 'available' ? html`
        <div class="wk-direct-directions" role="group" aria-label="직접 요청 방향">
          ${([0, 1] as const).map((index) => {
            const from = pair[index]
            const to = pair[index === 0 ? 1 : 0]
            return html`
              <button key=${index} type="button" class="wk-direct-direction" aria-pressed=${index === direction}
                aria-label=${`${from}에서 ${to}(으)로 보낸 요청`} onClick=${() => setDirection(index)}>
                <span><${KeeperBadge} id=${from} size="sm" variant="sigil" /><b>${from}</b></span>
                <span aria-hidden="true">→</span>
                <span><${KeeperBadge} id=${to} size="sm" variant="sigil" /><b>${to}</b></span>
              </button>`
          })}
        </div>
        <${DirectRequestHistory} key=${direction} sender=${sender} receiver=${receiver} refreshVersion=${refreshVersion} />
      ` : html`<p class="wk-direct-message" role="status">${unavailableMessage(access)}</p>`}
    </div>
  `
}
