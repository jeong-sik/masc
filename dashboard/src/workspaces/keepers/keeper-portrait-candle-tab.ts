/** Keeper-owned wardrobe. All try-ons are read-only portrait requests. */
import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type SyntheticEvent,
} from 'react'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { followReads } from '../../core/observer-notice'
import { formatObserved } from '../../core/resource-cache'
import { EQUIPMENT_IDS, PORTRAIT_ITEM_LABELS, PORTRAIT_SLOTS, isPortraitSlot, type KeeperEquipment, type KeeperPortraitStyle, type KeeperScene } from '../../lib/keeper-portrait'
import { canFetchPortraitForSession, useAuthenticatedPortrait } from '../../lib/portrait-cache'
import { ROUTE } from '../../routes/paths'
import type { ResolvedRoute } from '../../routes/router'
import { canAccessKeeperPrivateContent, keeperOwnershipKey } from './keeper-access'
import { KeeperMemoryScene } from './keeper-memory-scene'
import { KeeperGiftWindows } from './keeper-gift-windows'
import { kSigil } from '../../components/keeper-badge'
import { ShopkeeperPortrait } from './shopkeeper-receipts'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { fetchKeeperCandleLedger } from '../../api/candle-relay'
import { buildPortraitPreviewUrl, fetchKeeperItemsApi } from './keeper-items-api'
import type {
  CandleLedgerEventRow,
  KeeperCandleLedgerData,
  KeeperItemsData,
  KeeperRosterItem,
  PortraitSlot,
} from './types'
import { formatMilliCandleObserved } from '../../api/keeper-diagnostics'

export interface KeeperPortraitCandleTabProps {
  /** The address the Keepers screen is drawn for. */
  readonly route: ResolvedRoute
  readonly keeper: KeeperRosterItem
  readonly onMutated: () => void
  readonly onOpenChatDraft?: (request: string) => void
}

const SCENE_OPTIONS = [
  { scene: null, label: '초상화' },
  { scene: 'chapel', label: '예배당' },
  { scene: 'eclipse', label: '일식' },
] as const satisfies readonly { scene: KeeperScene | null; label: string }[]

const PORTRAIT_STYLES = [
  { style: null, label: '자동' },
  { style: 'classic', label: '클래식' },
  { style: 'gothic', label: '고딕' },
  { style: 'gore', label: '고어' },
] as const satisfies readonly { style: KeeperPortraitStyle | null; label: string }[]

const SLOT_NAMES: Record<PortraitSlot, string> = {
  face: '얼굴', neck: '목', head: '머리', hand: '손', base: '받침', back: '등',
}

export function KeeperPortraitCandleTab(props: KeeperPortraitCandleTabProps) {
  const { keeper } = props
  return html`<${Wardrobe} key=${JSON.stringify([sessionEpoch.value, keeper.name, keeperOwnershipKey(keeper.ownership),
    canAccessKeeperPrivateContent(keeper.ownership, authSession.value)])} route=${props.route} keeper=${keeper}
    onOpenChatDraft=${props.onOpenChatDraft} />`
}

function Wardrobe({ route, keeper, onOpenChatDraft }: Pick<KeeperPortraitCandleTabProps, 'route' | 'keeper' | 'onOpenChatDraft'>) {
  const [catalogFilter, setCatalogFilter] = useState<PortraitSlot | 'owned' | 'affordable' | ''>('')
  const canReadItems = canAccessMemberWorkspace(authSession.value)
  const canSeeScenes = canAccessKeeperPrivateContent(keeper.ownership, authSession.value)
  const [ledger, setLedger] = useState<KeeperCandleLedgerData | null>(null)
  const [items, setItems] = useState<KeeperItemsData | null>(null)
  const [loadError, setLoadError] = useState<string | null>(null)
  const [scene, setScene] = useState<KeeperScene | null>(null)
  const [sceneRefresh, setSceneRefresh] = useState(0)
  const [portraitStyle, setPortraitStyle] = useState<KeeperPortraitStyle | null>(null)
  const [previewItemId, setPreviewItemId] = useState<KeeperEquipment[PortraitSlot] | null>(null)
  const [loading, setLoading] = useState(true)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
    }
  }, [])

  const loadAll = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const targetKeeper = keeper.name
    const startEpoch = currentSessionEpoch()
    const curSession = authSession.peek()
    if (!canAccessMemberWorkspace(curSession)) {
      setLoading(false)
      return
    }
    setLoading(true)
    const allowItems = canAccessMemberWorkspace(curSession)
    const [ledRes, itRes] = await Promise.all([
      fetchKeeperCandleLedger(targetKeeper, 100, ctrl.signal),
      allowItems ? fetchKeeperItemsApi(targetKeeper, ctrl.signal) : Promise.resolve(null),
    ])
    if (!mountedRef.current || !isEpochCurrent(startEpoch) || ctrl.signal.aborted) {
      return
    }
    loadAbortRef.current = null
    setLoading(false)
    const errors: string[] = []
    if (ledRes.ok) {
      setLedger(ledRes.value)
    } else if (ledRes.error.kind !== 'aborted' && ledRes.error.kind !== 'epoch_stale') {
      setLedger(null)
      errors.push(`원장 조회 실패: ${ledRes.error.message}`)
    }
    if (itRes) {
      if (itRes.ok) {
        setItems(itRes.value)
      } else if (itRes.error.kind !== 'aborted' && itRes.error.kind !== 'epoch_stale') {
        setItems(null)
        errors.push(`아이템 조회 실패: ${itRes.error.message}`)
      }
    } else {
      setItems(null)
    }
    setLoadError(errors.length > 0 ? errors.join(' · ') : null)
  }, [keeper.name, canReadItems])

  useEffect(() => {
    setLedger(null)
    setItems(null)
    setLoadError(null)
    void loadAll()
    return () => {
      loadAbortRef.current?.abort()
    }
  }, [loadAll, keeper.candle_account_revision])

  useEffect(() => {
    return followReads(['candle_ledger'], () => { void loadAll() })
  }, [loadAll])

  const wallet = canReadItems && items?.status === 'ready' ? items : null
  const owned = wallet?.owned_items ?? ledger?.balance?.owned_items
  const closedPortrait = canReadItems && items && items.status !== 'ready' ? items.portrait : null
  const equipped = closedPortrait
    ? closedPortrait.state === 'ready' ? closedPortrait.equipment : null
    : wallet?.equipment ?? keeper.portrait_equipment
  const displayedCatalog = wallet?.catalog.filter(item => {
    switch (catalogFilter) {
      case '': return true
      case 'owned': return wallet.owned_items.includes(item.id)
      case 'affordable': return !wallet.owned_items.includes(item.id) && item.price_milli !== null
        && BigInt(item.price_milli) <= BigInt(wallet.balance_milli)
      default: return item.slot === catalogFilter
    }
  }) ?? []
  const preview = wallet?.catalog.find(item => item.id === previewItemId)
  function chatRequest() {
    if (!preview || !wallet) return null
    if (wallet.owned_items.includes(preview.id)) {
      if (equipped?.[preview.slot] === preview.id) return null
      return `${preview.id} 장신구를 ${preview.slot} 부위에 착용해 줘.`
    }
    if (preview.price_milli === null || BigInt(preview.price_milli) > BigInt(wallet.balance_milli)) return null
    return `${preview.id} 장신구를 최대 ${preview.price_milli} milli-Candle에 구매하고 착용해 줘.`
  }
  const requestText = loading || scene ? null : chatRequest()
  const canPreview = equipped !== null && canFetchPortraitForSession(authSession.value)
  const portraitUrl = buildPortraitPreviewUrl(keeper.name, 256, previewItemId, equipped, portraitStyle)
  const imageLabel = `${keeper.name} · ${SCENE_OPTIONS.find(option => option.scene === scene)!.label}`
  const authenticatedPortraitSrc = useAuthenticatedPortrait(scene || equipped === null ? null : portraitUrl)
  const [failedSrc, setFailedSrc] = useState<string | null>(null)

  const eventColumns = useMemo<readonly DataTableColumn<CandleLedgerEventRow>[]>(() => [
    { id: 'seq', header: '순서', accessor: (r) => r.seq, numeric: true, sortable: true },
    { id: 'kind', header: '종류', accessor: (r) => r.kind, sortable: true },
    { id: 'summary', header: '내용', accessor: (r) => r.summary || '없음' },
    { id: 'at', header: '시각', accessor: (r) => r.at_rfc3339 || String(r.at_unix) },
  ], [])

  const unread = loading ? '…' : '—'
  // With a balance error the ledger was read, and still nobody knows whether the Keeper has a balance.
  const noBalance = ledger?.balance_error === null ? '없음' : unread
  const balanceMilli = wallet?.balance_milli ?? ledger?.balance?.balance_milli
  const balanceDisplay = balanceMilli == null ? noBalance : formatObserved(formatMilliCandleObserved(balanceMilli))
  const decayedDisplay = ledger?.balance
    ? formatObserved(formatMilliCandleObserved(ledger.balance.decayed_milli))
    : noBalance

  const giftLink = route.workspace === 'keepers' && route.entityId === keeper.name
    && route.entityTab === 'portrait-candle' && route.query['gift-windows'] === '1'
  return html`
    <div className="kp-scroll-pane" data-keeper-tab="portrait-candle">
      <div className="kp-card-head">
        <h3>초상화 · Candle</h3>
        <div className="kp-pill-row">
          ${canReadItems && html`<a className="btn-ghost btn-sm" href=${`#${ROUTE.workCandle}`}>모든 Keeper의 Candle</a>`}
          <${RefreshButton} reading=${loading} onRefresh=${() => { setSceneRefresh(value => value + 1); return loadAll() }} />
        </div>
      </div>

      <p className="kp-roster-sub" role="note" title="장신구를 골라 미리 입혀 보세요. 실제 구매와 착용은 Keeper가 자신의 지갑에서 결정합니다.">
        미리보기 전용 · 실제 구매와 착용은 Keeper가 결정합니다.
      </p>

      <div className="kp-grid-2 kp-wardrobe-grid" data-landscape=${scene !== null}>
        <section className="kp-portrait-stage" aria-label="Keeper 미리보기">
            ${canSeeScenes && html`
              <fieldset className="kp-portrait-styles kp-scene-selector">
                <legend>초상화와 기억 풍경</legend>
                <div className="kp-modes">
                  ${SCENE_OPTIONS.map(option => html`
                    <button key=${option.label} type="button" className="kp-mode-btn"
                      title=${option.scene ? `현재 기억과 착용한 장비로 ${option.label} 장면 그리기` : undefined}
                      aria-pressed=${scene === option.scene} onClick=${() => setScene(option.scene)}>
                      ${option.label}
                    </button>
                  `)}
                </div>
              </fieldset>
            `}
            ${scene && canSeeScenes
              ? html`<${KeeperMemoryScene} key=${scene} keeper=${keeper.name} scene=${scene}
                  readKey=${JSON.stringify([keeper.candle_account_revision, keeper.runtime_id, sceneRefresh])}
                  label=${SCENE_OPTIONS.find(option => option.scene === scene)!.label} />`
              : authenticatedPortraitSrc !== null && failedSrc !== authenticatedPortraitSrc
              ? html`
                  <img
                    className="kp-portrait-preview"
                    src=${authenticatedPortraitSrc}
                    data-portrait-url=${portraitUrl}
                    alt=${imageLabel}
                    onError=${() => setFailedSrc(authenticatedPortraitSrc)}
                  />
                `
              : html`
                  <div
                    className="kp-portrait-preview kp-hero-portrait-sigil"
                    data-portrait-url=${portraitUrl}
                    role="img"
                    aria-label=${imageLabel}
                  >
                    ${kSigil(keeper.name)}
                  </div>
                `}
            ${!scene && canPreview && html`
              <fieldset className="kp-portrait-styles">
                <legend>화풍 미리보기</legend>
                <div className="kp-modes">
                  ${PORTRAIT_STYLES.map(({ style, label }) => html`
                    <button key=${label} type="button" className="kp-mode-btn"
                      aria-pressed=${portraitStyle === style} onClick=${() => setPortraitStyle(style)}>
                      ${label}
                    </button>
                  `)}
                </div>
              </fieldset>
            `}
            <div className="kp-pill-row">
              <span className="kp-pill" data-tone="brass">
                잔액 ${balanceDisplay} C
              </span>
              <span className="kp-pill">
                누적 감쇠 ${decayedDisplay} C
              </span>
              ${!scene && previewItemId !== null && html`
                <span className="kp-pill" data-tone="info">미리보기 · ${PORTRAIT_ITEM_LABELS[previewItemId]}</span>
                <button type="button" className="btn-ghost" onClick=${() => setPreviewItemId(null)}>
                  미리보기 초기화
                </button>
              `}
            </div>
        </section>
        <section className="kp-card kp-wardrobe-outfit" aria-label="착용 장신구">

          ${closedPortrait?.state === 'unavailable' && html`<p role="status">${closedPortrait.reason}</p>`}
          ${requestText && onOpenChatDraft && html`
            <button type="button" className="btn-primary" onClick=${() => {
              if (!loadAbortRef.current) onOpenChatDraft(requestText)
            }}>
              대화 초안에 담기
            </button>
          `}
          ${requestText && html`
            <details>
              <summary>Keeper 대화 요청 문구</summary>
              <textarea className="kp-input" aria-label="Keeper에게 보낼 문구" readOnly value=${requestText}
                onFocus=${(e: ReactFocusEvent) => (e.currentTarget as HTMLTextAreaElement).select()} />
            </details>
          `}

          <div className="kp-card-head">
            <h3>착용 장신구</h3>
          </div>
          <div className="kp-outfit">
            ${PORTRAIT_SLOTS.map(slot => html`
              <div key=${slot} className="kp-kv-box">
                <span className="kp-kv-k">${SLOT_NAMES[slot]}</span>
                <span className="kp-kv-v">${equipped ? PORTRAIT_ITEM_LABELS[equipped[slot]] : '미확인'}</span>
              </div>
            `)}
          </div>
          ${!wallet && canReadItems && html`
            <label className="kp-field-row">장신구 미리보기
              <select className="kp-input" value=${previewItemId ?? ''} onInput=${(e: SyntheticEvent) => {
                const id = (e.currentTarget as HTMLSelectElement).value
                setPreviewItemId(PORTRAIT_SLOTS.flatMap(slot => EQUIPMENT_IDS[slot].slice(1)).find(item => item === id) ?? null)
              }}>
                <option value="">현재 착용</option>
                ${PORTRAIT_SLOTS.map(slot => html`<optgroup key=${slot} label=${SLOT_NAMES[slot]}>
                  ${EQUIPMENT_IDS[slot].slice(1).map(id => html`<option key=${id} value=${id}>${PORTRAIT_ITEM_LABELS[id]}</option>`)}
                </optgroup>`)}
              </select>
            </label>
          `}
        </section>

        <!-- Candle Balance, Policy & Ornament Catalog -->
        <section className="kp-card kp-wardrobe-shop" aria-label="Candle 상점 및 원장 정책">
          <div className="kp-card-head">
            <h3>Candle 상점</h3>
            <span className="kp-pill" data-tone=${loadError ? 'bad' : ledger?.policy_configuration === 'enabled' ? 'brass' : 'default'}>
              ${loading && !ledger && !items
                ? '불러오는 중'
                : loadError
                  ? '조회 실패'
                  : ledger?.policy_configuration ?? items?.status ?? (!canReadItems ? '권한 필요' : 'off')}
            </span>
          </div>
          ${ledger?.balance_error && html`<p role="alert">잔액 계산 실패 · ${ledger.balance_error}</p>`}
          ${loadError && html`
            <div className="ap-error" role="alert">${loadError}</div>
          `}

          <${ShopkeeperPortrait} keeper=${keeper}>
            <div className="kp-grid-2">
              <div className="kp-kv-box">
                <span className="kp-kv-k">가격 정책</span>
                <span className="kp-kv-v">${ledger?.pricing_mode ?? unread}</span>
              </div>
              <div className="kp-kv-box">
                <span className="kp-kv-k">잔액 반감기</span>
                <span className="kp-kv-v">${!ledger ? unread : ledger.half_life_hours !== null ? `${ledger.half_life_hours}h` : '없음'}</span>
              </div>
              <div className="kp-kv-box">
                <span className="kp-kv-k">전체 유통량</span>
                <span className="kp-kv-v">
                  ${ledger?.supply ? `${formatObserved(formatMilliCandleObserved(ledger.supply.circulating_milli))} C` : '미확인'}
                </span>
              </div>
              <div className="kp-kv-box">
                <span className="kp-kv-k">내 장신구</span>
                <span className="kp-kv-v">${owned ? `${owned.length}개` : '미확인'}</span>
              </div>
            </div>
          </${ShopkeeperPortrait}>

          ${wallet
            ? html`
                <div className="kp-card-head">
                  <h3>장신구 ${displayedCatalog.length}개</h3>
                  <select className="kp-input" aria-label="카탈로그 필터" value=${catalogFilter}
                    onInput=${(e: SyntheticEvent) => {
                      const slot = (e.currentTarget as HTMLSelectElement).value
                      setCatalogFilter(isPortraitSlot(slot) || slot === 'owned' || slot === 'affordable' ? slot : '')
                    }}>
                    <option value="">전체 장신구</option>
                    <option value="owned">보유</option>
                    <option value="affordable">구매 가능</option>
                    ${PORTRAIT_SLOTS.map(slot => html`<option key=${slot} value=${slot}>${SLOT_NAMES[slot]}</option>`)}
                  </select>
                </div>
                <div className="kp-catalog">
                  ${displayedCatalog.length === 0 && html`<div className="kp-empty">해당하는 장신구가 없습니다.</div>`}
                  ${displayedCatalog.map(cat => {
                    const price = cat.price_milli === null ? null : BigInt(cat.price_milli)
                    const shortfall = price !== null
                      ? price - BigInt(wallet.balance_milli) : null
                    const worn = equipped?.[cat.slot] === cat.id
                    const have = wallet.owned_items.includes(cat.id)
                    const priceText = price === null ? '가격 미설정' : price === 0n ? '무료' : `${formatObserved(formatMilliCandleObserved(cat.price_milli))} C`
                    return html`
                      <div key=${cat.id} className="kp-field-row">
                        <div>
                          <div className="kp-roster-name">${PORTRAIT_ITEM_LABELS[cat.id]}</div>
                          <div className="kp-roster-sub">${SLOT_NAMES[cat.slot]} · ${priceText}
                            ${have ? ' · 보유' : shortfall !== null && shortfall > 0n
                              ? ` · ${formatObserved(formatMilliCandleObserved(shortfall.toString()))} C 부족` : shortfall !== null ? ' · 구매 가능' : ''}
                            ${worn ? ' · 착용 중' : ''}
                          </div>
                        </div>
                        <button type="button" className="btn-ghost" aria-label=${`${PORTRAIT_ITEM_LABELS[cat.id]} 미리보기`}
                          aria-pressed=${previewItemId === cat.id}
                          onClick=${() => { setScene(null); setPreviewItemId(previewItemId === cat.id ? null : cat.id) }}>
                          미리보기
                        </button>
                      </div>
                    `
                  })}
                </div>
              `
            : !canReadItems
              ? html`
                  <div className="kp-empty" data-testid="candle-catalog-member-locked" role="status">
                    Candle 상점 카탈로그 조회는 작업 공간 구성원 로그인 세션 전용입니다.
                  </div>
                `
              : loading
                ? html`
                    <div className="kp-empty" role="status">
                      Candle 상점 카탈로그를 불러오는 중…
                    </div>
                  `
                : loadError && !items
                  ? html`
                      <div className="kp-empty" role="alert">
                        Candle 상점 카탈로그를 불러오지 못했습니다.
                      </div>
                    `
                  : html`
                      <div className="kp-empty">
                        ${items?.status === 'disabled'
                          ? `Candle 상점 비활성: ${items.reason}`
                          : 'Candle 상점이 꺼져 있습니다 (초상화 장신구 전용 보상 화폐).'}
                      </div>
                    `}
        </section>
      </div>

      <${KeeperGiftWindows} keeper=${keeper} linked=${giftLink} />

      <!-- Candle Personal History -->
      <section className="kp-card" aria-label="Candle 원장 이력">
        <div className="kp-card-head">
          <h3>Candle 기록 (${ledger?.recent_events.length ?? unread})</h3>
        </div>
        <${DataTable}
          data=${ledger?.recent_events ?? []}
          columns=${eventColumns}
          getRowId=${(r: CandleLedgerEventRow) => String(r.seq)}
          maxHeight=${260}
          emptyLabel=${ledger
            ? 'Candle 원장 이벤트 없음'
            : !canReadItems
              ? 'Candle 기록은 작업 공간 멤버만 볼 수 있습니다.'
              : loading ? 'Candle 기록을 불러오는 중…' : 'Candle 기록을 불러오지 못했습니다.'}
          caption="Candle 기록"
        />
      </section>
    </div>
  `
}
