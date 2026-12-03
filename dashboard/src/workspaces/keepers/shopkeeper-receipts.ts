import { html } from 'htm/preact'
import { useCallback, useEffect, useId, useRef, useState } from 'preact/hooks'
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

type Buyer = Pick<KeeperRosterItem, 'name' | 'ownership' | 'candle_account_revision'>

const REACTIONS = {
  head: '상인은 빈 정수리에 손을 얹었다.',
  face: '상인은 한쪽 눈을 가늘게 뜨고 눈가에 손을 댔다.',
  neck: '상인은 옷깃을 꼭 쥐었다.',
  hand: '상인은 빈 손바닥을 한참 들여다봤다.',
  back: '상인은 아쉬운 듯 어깨 너머를 돌아봤다.',
  base: '상인은 발밑의 빈자리를 내려다봤다.',
} satisfies Record<PortraitSlot, string>

const printedDate = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium', timeStyle: 'long', timeZone: 'UTC' })

export function ShopkeeperPortrait({ keeper }: { readonly keeper: Buyer }) {
  if (!canAccessKeeperPrivateContent(keeper.ownership, authSession.value)) {
    return html`<img class="kp-shopkeeper-wall" src=${shopPortrait} alt="Candle 상점 주인의 초상화" />`
  }
  return html`<${ReceiptDrawer} key=${JSON.stringify([sessionEpoch.value, keeper.name, keeperOwnershipKey(keeper.ownership)])}
    keeper=${keeper} />`
}

function ReceiptDrawer({ keeper }: { readonly keeper: Buyer }) {
  const [open, setOpen] = useState(false)
  const id = useId()
  return html`<div class="kp-shopkeeper">
    <button type="button" class="kp-shopkeeper-trigger" aria-expanded=${open} aria-controls=${id}
      onClick=${() => setOpen(!open)}>
      <img class="kp-shopkeeper-wall" src=${shopPortrait} alt="" />
      <span><strong>상점 주인</strong><small>${open ? '영수증 서랍 닫기' : '영수증 서랍 열기'}</small></span>
    </button>
    <div id=${id}>${open && html`<${ReceiptBook} keeper=${keeper} />`}</div>
  </div>`
}

function ReceiptBook({ keeper }: { readonly keeper: Buyer }) {
  const name = keeper.name
  const [cursors, setCursors] = useState<readonly (number | null)[]>([null])
  const before = cursors.at(-1) ?? null
  const previousRevision = useRef(keeper.candle_account_revision)
  const read = useKeeperRead(useCallback(
    (signal: AbortSignal) => readShopReceipts(name, before, signal), [name, before],
  ))
  const refresh = read.refresh
  const [selected, setSelected] = useState<number | null>(null)
  useEffect(() => {
    if (previousRevision.current !== keeper.candle_account_revision) {
      previousRevision.current = keeper.candle_account_revision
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

  const page = read.data?.before === before ? read.data : null
  const entries = page?.rows
  const next = page?.next ?? null
  const receipt = entries?.find(row => row.seq === selected) ?? entries?.[0]
  return html`<section class="kp-shop-receipt-book" aria-label="구매 영수증">
    <${KeeperReadNotice} read=${{ ...read, data: page }} label="구매 영수증" />
    ${read.received && entries?.length === 0 && html`<p class="kp-empty">${before === null
      ? '아직 이 Keeper의 구매 영수증이 없습니다.' : '이보다 오래된 영수증이 없습니다.'}</p>`}
    ${entries && entries.length > 1 && html`<label class="kp-shop-receipt-picker">지난 영수증
      <select class="kp-input" value=${String(receipt?.seq)} onChange=${(e: Event) =>
        setSelected(Number((e.currentTarget as HTMLSelectElement).value))}>
        ${entries.map(row => html`<option key=${row.seq} value=${String(row.seq)}>
          № ${row.seq} · ${PORTRAIT_ITEM_LABELS[row.item]}
        </option>`)}
      </select>
    </label>`}
    ${receipt && html`<${PrintedReceipt} keeper=${name} receipt=${receipt} />`}
    ${read.data !== null && (cursors.length > 1 || next !== null) && html`
      <div class="kp-lifecycle-bar" aria-label="영수증 페이지">
        ${cursors.length > 1 && html`
          <button type="button" class="btn-ghost" disabled=${read.loading}
            onClick=${() => { setSelected(null); setCursors(current => current.slice(0, -1)) }}>최근 영수증</button>`}
        ${next !== null && html`
          <button type="button" class="btn-ghost" disabled=${read.loading}
            onClick=${() => { setSelected(null); setCursors(current => [...current, next]) }}>이전 영수증</button>`}
      </div>`}
  </section>`
}

function PrintedReceipt({ keeper, receipt }: { readonly keeper: string; readonly receipt: ShopReceipt }) {
  return html`<article class="kp-shop-receipt-paper" aria-label=${`영수증 ${receipt.seq}`}>
    <header><h4>Candle 상점</h4><span>№ ${receipt.seq}</span></header>
    <p class="kp-shop-receipt-details">구매자 ${keeper} · <time datetime=${receipt.at}>${printedDate.format(Date.parse(receipt.at))}</time></p>
    <div class="kp-shop-receipt-sale">
      <strong>${PORTRAIT_ITEM_LABELS[receipt.item]}</strong>
      <span aria-label="결제 금액">${formatObserved(formatCandleMilli(receipt.amount_milli))} C</span>
    </div>
    <figure class="kp-shop-receipt-print">
      <div class="kp-shop-receipt-press">
        <span class="kp-shop-receipt-ink" data-slot=${receipt.slot} aria-hidden="true"></span>
        <${ShopReceiptItemMark} item=${receipt.item} />
      </div>
      <figcaption>${REACTIONS[receipt.slot]}</figcaption>
    </figure>
  </article>`
}
