import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { authSession, sessionEpoch } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { PORTRAIT_ITEM_LABELS } from '../../lib/keeper-portrait'
import { canAccessKeeperPrivateContent, keeperOwnershipKey } from './keeper-access'
import { GiftWindowArt } from './keeper-gift-window-art'
import { readGiftWindows, type GiftWindowReceipt } from './keeper-gift-windows-api'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import type { KeeperRosterItem } from './types'

interface Props {
  readonly keeper: Pick<KeeperRosterItem, 'name' | 'ownership' | 'candle_account_revision'>
  readonly linked: boolean
}

export function KeeperGiftWindows(props: Props) {
  if (!canAccessKeeperPrivateContent(props.keeper.ownership, authSession.value)) {
    return props.linked ? html`<section className="kp-card" aria-label="이어지는 창문">
      <h3>이어지는 창문</h3><p role="status">이 Keeper의 선물 엽서를 열 권한이 없습니다.</p>
    </section>` : null
  }
  return html`<${GiftShelf} key=${JSON.stringify([sessionEpoch.value, props.keeper.name, keeperOwnershipKey(props.keeper.ownership)])}
    ...${props} />`
}

function GiftShelf({ keeper, linked }: Props) {
  const name = keeper.name
  const read = useKeeperRead(useCallback((signal: AbortSignal) => readGiftWindows(name, signal), [name]))
  const refresh = read.refresh
  const [selection, setSelection] = useState<number | null>(null)
  const gallery = useRef<HTMLElement>(null)
  const priorRevision = useRef(keeper.candle_account_revision)

  useLayoutEffect(() => {
    if (linked) gallery.current?.focus()
  }, [linked])

  useEffect(() => {
    if (priorRevision.current !== keeper.candle_account_revision) {
      priorRevision.current = keeper.candle_account_revision
      void refresh()
    }
  }, [keeper.candle_account_revision, refresh])

  useEffect(() => {
    const reread = () => { void refresh() }
    const frames = subscribeObserverFrames(frame => {
      if (extractObserverTopics(frame).includes('candle_ledger')) reread()
    })
    const reconnect = subscribeObserverReconnect(reread)
    const resync = subscribeObserverResync(reread)
    return () => { frames(); reconnect(); resync() }
  }, [refresh])

  const gifts = read.error === null ? read.data : null
  const gift = gifts?.find(row => row.seq === selection) ?? gifts?.[0]
  if (!linked && !gift && !read.error) return null

  return html`<section className="kp-card" aria-label="이어지는 창문" tabIndex="-1" ref=${gallery}>
    <div className="kp-card-head"><h3>이어지는 창문</h3>
      ${gifts && gifts.length > 1 && html`<label>선물 기록
        <select className="kp-select" value=${String(gift?.seq ?? '')} onChange=${(e: SyntheticEvent) =>
          setSelection(Number((e.currentTarget as HTMLSelectElement).value))}>
          ${gifts.map(row => html`<option key=${row.seq} value=${String(row.seq)}>
            ${row.from_keeper} → ${row.to_keeper} · ${PORTRAIT_ITEM_LABELS[row.item]} · #${row.seq}
          </option>`)}
        </select>
      </label>`}
    </div>
    ${!gifts && !read.received && html`<${KeeperReadNotice} label="선물 엽서" read=${read} />`}
    ${gifts?.length === 0 && html`<p role="status">아직 주고받은 아이템이 없습니다. 다른 Keeper와 선물을 주고받으면 이곳에 창문이 생깁니다.</p>`}
    ${gift && html`<${GiftCard} key=${JSON.stringify([gift.seq, gift.from_keeper, gift.to_keeper, gift.item, gift.at])}
      receipt=${gift} itemLabel=${PORTRAIT_ITEM_LABELS[gift.item]} onChoose=${() => setSelection(gift.seq)} refresh=${refresh} />`}
  </section>`
}

function sameGift(a: GiftWindowReceipt, b: GiftWindowReceipt | undefined): boolean {
  return b !== undefined && a.seq === b.seq && a.from_keeper === b.from_keeper
    && a.to_keeper === b.to_keeper && a.item === b.item && a.at === b.at
}

type Match = { kind: 'joined' } | { kind: 'failure' | 'source_lost'; message: string }

async function matchGift(receipt: GiftWindowReceipt, signal: AbortSignal): Promise<Match> {
  const given = receipt.role === 'giver'
  const owner = given ? receipt.from_keeper : receipt.to_keeper
  const other = given ? receipt.to_keeper : receipt.from_keeper
  const source = await readGiftWindows(owner, signal, receipt.seq)
  if (!source.ok || !sameGift(receipt, source.value[0])) {
    return { kind: 'source_lost', message: '이 Keeper의 선물 엽서를 다시 확인할 수 없습니다.' }
  }
  const opposite = await readGiftWindows(other, signal, receipt.seq)
  if (!opposite.ok) {
    const denied = opposite.error.kind === 'forbidden' || opposite.error.kind === 'unauthorized'
    return { kind: 'failure', message: denied
      ? '상대 Keeper의 창문을 열 권한이 없습니다.'
      : '상대 Keeper의 창문을 불러오지 못했습니다.' }
  }
  return sameGift(receipt, opposite.value[0]) && opposite.value[0]?.role !== receipt.role
    ? { kind: 'joined' }
    : { kind: 'failure', message: '이 선물과 이어지는 창문을 찾을 수 없습니다.' }
}

function GiftCard({ receipt, itemLabel, onChoose, refresh }: {
  readonly receipt: GiftWindowReceipt
  readonly itemLabel: string
  readonly onChoose: () => void
  readonly refresh: () => Promise<unknown>
}) {
  // Remember the user's choice through a feed refresh. Every new inventory
  // observes a fresh receipt object and requires a fresh match on both sides.
  const [wantPair, setWantPair] = useState(false)
  const [checked, setChecked] = useState<{ receipt: GiftWindowReceipt; result: Match } | null>(null)
  const other = receipt.role === 'giver' ? receipt.to_keeper : receipt.from_keeper
  useEffect(() => {
    if (!wantPair) return
    const controller = new AbortController()
    void matchGift(receipt, controller.signal).then(result => {
      if (!controller.signal.aborted) setChecked({ receipt, result })
    })
    return () => controller.abort()
  }, [receipt, wantPair])

  const reveal = wantPair && checked?.receipt === receipt ? checked.result : null
  const loading = wantPair && reveal === null
  if (reveal?.kind === 'source_lost') return html`<div className="kp-lifecycle-bar">
    <span role="alert">${reveal.message}</span>
    <button type="button" className="btn-ghost" onClick=${() => void refresh()}>선물 엽서 다시 읽기</button>
  </div>`

  const joined = reveal?.kind === 'joined'
  return html`<div>
    <${GiftWindowArt} receipt=${receipt} itemLabel=${itemLabel} view=${joined ? 'joined' : receipt.role} />
    <div className="kp-lifecycle-bar">
      <span>${receipt.from_keeper} → ${receipt.to_keeper} · ${itemLabel}</span>
      ${joined
        ? html`<button type="button" className="btn-ghost" onClick=${() => {
          setWantPair(false)
          setChecked(null)
        }}>내 창문만 보기</button>`
        : html`<button type="button" className="btn-ghost" disabled=${loading} onClick=${() => {
            onChoose()
            setWantPair(true)
            if (reveal?.kind === 'failure') void refresh()
          }}>
            ${loading ? '창문을 맞추는 중…' : `${other}의 창문 맞춰 보기`}
          </button>`}
    </div>
    ${reveal?.kind === 'failure' && html`<p role="alert">${reveal.message}</p>`}
  </div>`
}
