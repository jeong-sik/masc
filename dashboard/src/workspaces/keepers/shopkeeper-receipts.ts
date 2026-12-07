import { type ReactNode, useCallback, useEffect, useId, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { authSession, sessionEpoch } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { formatObserved } from '../../core/resource-cache'
import { PORTRAIT_ITEM_LABELS, type PortraitSlot } from '../../lib/keeper-portrait'
import shopPortrait from '../../assets/candle/shopkeeper-wall.webp'
import { canAccessKeeperPrivateContent, keeperOwnershipKey } from './keeper-access'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { formatCandleMilli } from './keepers-api'
import { ShopReceiptItemMark } from './shop-receipt-item-mark'
import { readShopReceipts, type ShopReceipt } from './shopkeeper-receipts-api'
import type { KeeperRosterItem } from './types'
import './shopkeeper-receipts.css'

type Buyer = Pick<KeeperRosterItem, 'name' | 'ownership'>

const REACTIONS = {
  head: '상인은 빈 정수리에 손을 얹었다.',
  face: '상인은 한쪽 눈을 가늘게 뜨고 눈가에 손을 댔다.',
  neck: '상인은 옷깃을 꼭 쥐었다.',
  hand: '상인은 빈 손바닥을 한참 들여다봤다.',
  back: '상인은 아쉬운 듯 어깨 너머를 돌아봤다.',
  base: '상인은 발밑의 빈자리를 내려다봤다.',
} satisfies Record<PortraitSlot, string>

const printedDate = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'long', timeZone: 'UTC' })

// He sells what he once wore; each receipt prints the gesture he makes
// toward the place the sold piece used to sit (REACTIONS above).
const PROFILE = [
  '진열대의 장신구는 모두 그가 한때 걸치던 것이다.',
  '하나를 내줄 때마다 그 자리가 허전한 듯 손을 댄다. 영수증에는 그 몸짓이 찍힌다.',
  '늘 반쯤 졸고 있지만 장부는 한 줄도 고치지 않는다. 지난 거래는 서랍에 그대로 남는다.',
] as const

interface ShopkeeperProps {
  readonly keeper: Buyer
  /** The shop's own facts, shown under the counter. */
  readonly children?: ReactNode
}

/** The shop counter: his portrait on the wall, the receipt drawer under it, his story beside it. */
export function ShopkeeperPortrait({ keeper, children }: ShopkeeperProps) {
  return html`<div className="kp-shopkeeper">
    ${canAccessKeeperPrivateContent(keeper.ownership, authSession.value)
      ? html`<${ReceiptDrawer} key=${JSON.stringify([sessionEpoch.value, keeper.name, keeperOwnershipKey(keeper.ownership)])}
          keeper=${keeper} />`
      : html`<div className="kp-shopkeeper-counter">
          <figure className="kp-shopkeeper-wall"><${HungPortrait} alt="Candle 상점 주인의 초상화" /></figure>
          <${Profile} />
        </div>`}
    ${children}
  </div>`
}

function HungPortrait({ alt }: { readonly alt: string }) {
  return html`<span className="kp-shopkeeper-frame"><img src=${shopPortrait} alt=${alt} /></span>`
}

function Profile() {
  return html`<section className="kp-shopkeeper-profile" aria-label="상점 주인 소개">
    <header><small>상점 주인</small><h4>잠든 상인</h4></header>
    ${PROFILE.map(line => html`<p key=${line}>${line}</p>`)}
  </section>`
}

function ReceiptDrawer({ keeper }: { readonly keeper: Buyer }) {
  const [open, setOpen] = useState(false)
  const id = useId()
  // The portrait inside the button is decorative; the drawer front names it.
  return html`
    <div className="kp-shopkeeper-counter">
      <button type="button" className="kp-shopkeeper-wall" aria-expanded=${open} aria-controls=${id}
        aria-label=${open ? '상점 주인 영수증 서랍 닫기' : '상점 주인 영수증 서랍 열기'}
        onClick=${() => setOpen(!open)}>
        <${HungPortrait} alt="" />
        <span className="kp-shopkeeper-drawer">${open ? '영수증 서랍 닫기' : '영수증 서랍 열기'}</span>
      </button>
      <${Profile} />
    </div>
    <div id=${id}>${open && html`<${ReceiptBook} keeper=${keeper} />`}</div>`
}

function ReceiptBook({ keeper }: { readonly keeper: Buyer }) {
  const name = keeper.name
  const [cursors, setCursors] = useState<readonly (number | null)[]>([null])
  const before = cursors.at(-1) ?? null
  const read = useKeeperRead(useCallback(
    (signal: AbortSignal) => readShopReceipts(name, before, signal), [name, before],
  ))
  const refresh = read.refresh
  const [selected, setSelected] = useState<number | null>(null)
  useEffect(() => {
    const reread = () => { void refresh() }
    const frames = subscribeObserverFrames(frame => {
      if (extractObserverTopics(frame).includes('candle_shop_receipts')) reread()
    })
    const reconnect = subscribeObserverReconnect(reread)
    const resync = subscribeObserverResync(reread)
    return () => { frames(); reconnect(); resync() }
  }, [refresh])

  const page = read.data?.before === before ? read.data : null
  const entries = page?.rows
  const next = page?.next ?? null
  const receipt = entries?.find(row => row.seq === selected) ?? entries?.[0]
  return html`<section className="kp-shop-receipt-book" aria-label="구매 영수증">
    <${KeeperReadNotice} read=${{ ...read, data: page }} label="구매 영수증" />
    ${read.received && entries?.length === 0 && html`<p className="kp-empty">${before === null
      ? '아직 이 Keeper의 구매 영수증이 없습니다.' : '이보다 오래된 영수증이 없습니다.'}</p>`}
    ${entries && entries.length > 1 && html`<label className="kp-shop-receipt-picker">지난 영수증
      <select className="kp-input" value=${String(receipt?.seq)} onChange=${(e: SyntheticEvent) =>
        setSelected(Number((e.currentTarget as HTMLSelectElement).value))}>
        ${entries.map(row => html`<option key=${row.seq} value=${String(row.seq)}>
          № ${row.seq} · ${PORTRAIT_ITEM_LABELS[row.item]}
        </option>`)}
      </select>
    </label>`}
    ${receipt && html`<${PrintedReceipt} keeper=${name} receipt=${receipt} />`}
    ${read.data !== null && (cursors.length > 1 || next !== null) && html`
      <div className="kp-lifecycle-bar" aria-label="영수증 페이지">
        ${cursors.length > 1 && html`
          <button type="button" className="btn-ghost" disabled=${read.loading}
            onClick=${() => { setSelected(null); setCursors(current => current.slice(0, -1)) }}>최근 영수증</button>`}
        ${next !== null && html`
          <button type="button" className="btn-ghost" disabled=${read.loading}
            onClick=${() => { setSelected(null); setCursors(current => [...current, next]) }}>이전 영수증</button>`}
      </div>`}
  </section>`
}

function PrintedReceipt({ keeper, receipt }: { readonly keeper: string; readonly receipt: ShopReceipt }) {
  return html`<article className="kp-shop-receipt-paper" aria-label=${`영수증 ${receipt.seq}`}>
    <header><h4>Candle 상점</h4><span>№ ${receipt.seq}</span></header>
    <p className="kp-shop-receipt-details">구매자 ${keeper} · <time dateTime=${receipt.at}>${printedDate.format(Date.parse(receipt.at))}</time></p>
    <div className="kp-shop-receipt-sale">
      <strong>${PORTRAIT_ITEM_LABELS[receipt.item]}</strong>
      <span aria-label="결제 금액">${formatObserved(formatCandleMilli(receipt.amount_milli))} C</span>
    </div>
    <figure className="kp-shop-receipt-print">
      <div className="kp-shop-receipt-press">
        <span className="kp-shop-receipt-ink" data-slot=${receipt.slot} aria-hidden="true"></span>
        <${ShopReceiptItemMark} item=${receipt.item} />
      </div>
      <figcaption>${REACTIONS[receipt.slot]}</figcaption>
    </figure>
  </article>`
}
