import { html } from '../../lib/html'
import { useState } from 'react'
import { resolveWorkspaceUrl } from '../../core/auth'
import panorama from '../../assets/candle/gift-windows.webp'
import type { GiftWindowReceipt } from './keeper-gift-windows-api'
import './keeper-gift-window-art.css'

type Side = GiftWindowReceipt['role']

interface Props {
  readonly receipt: GiftWindowReceipt
  readonly view: Side | 'joined'
  readonly itemLabel: string
}

function Figure({ keeper, seq, side }: { keeper: string; seq: number; side: Side }) {
  const [failed, setFailed] = useState(false)
  const url = resolveWorkspaceUrl(`/api/v1/keepers/${encodeURIComponent(keeper)}/gift-windows/${seq}/figure.png`)
  return html`
    <span className="kp-gift-figure" data-side=${side}>
      ${failed
        ? html`<button type="button" className="kp-gift-figure-retry" onClick=${() => setFailed(false)}>
            ${keeper} 그림 다시 열기
          </button>`
        : html`<img src=${url} alt=${keeper} draggable="false" referrerPolicy="no-referrer"
            onError=${() => setFailed(true)} />`}
    </span>
  `
}

export function GiftWindowArt({ receipt, view, itemLabel }: Props) {
  const label = view === 'giver' ? `${receipt.from_keeper}가 선물을 건넨 창가`
    : view === 'recipient' ? `${receipt.to_keeper}가 ${itemLabel} 선물과 함께 걷는 골목`
      : `${receipt.from_keeper}의 창문과 ${receipt.to_keeper}가 ${itemLabel} 선물을 받은 골목`
  return html`
    <figure className="kp-gift-art" data-view=${view} aria-label=${label}>
      <div className="kp-gift-panorama">
        <img className="kp-gift-setting" src=${panorama} alt="" draggable="false" />
        ${view !== 'recipient' && html`<${Figure} key=${`giver/${receipt.from_keeper}/${receipt.seq}`}
          keeper=${receipt.from_keeper} seq=${receipt.seq} side="giver" />`}
        ${view !== 'giver' && html`<${Figure} key=${`recipient/${receipt.to_keeper}/${receipt.seq}`}
          keeper=${receipt.to_keeper} seq=${receipt.seq} side="recipient" />`}
        <span className="kp-gift-postmark" aria-hidden="true"
          style=${{ transform: `translate(-50%, -50%) rotate(${(receipt.seq % 23) - 16}deg)` }}>
          <span>№ ${String(receipt.seq).padStart(4, '0')}</span>
        </span>
      </div>
    </figure>
  `
}
