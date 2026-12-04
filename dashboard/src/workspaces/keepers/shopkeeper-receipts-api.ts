import { apiGet } from '../../core/transport'
import { isPortraitItem, PORTRAIT_SLOTS, type KeeperEquipment, type PortraitSlot } from '../../lib/keeper-portrait'
import { Schema } from '../../lib/wire-schema'

const Envelope = Schema.Struct({
  keeper: Schema.String,
  next_before_seq: Schema.NullOr(Schema.NonNegativeInt),
  receipts: Schema.Array(Schema.Struct({
    seq: Schema.NonNegativeInt,
    at: Schema.String.pipe(Schema.filter((at: string) => {
      const time = Date.parse(at)
      return at.length === 20 && Number.isFinite(time)
        && new Date(time).toISOString().replace('.000Z', 'Z') === at
    }, { description: 'Expected a UTC ledger timestamp at whole-second precision' })),
    item: Schema.String,
    amount_milli: Schema.String.pipe(Schema.pattern(/^(0|[1-9][0-9]*)$/)),
  })),
})

const decode = Schema.decodeUnknownSync(Envelope, { onExcessProperty: 'error' })

export interface ShopReceipt {
  readonly seq: number
  readonly at: string
  readonly item: KeeperEquipment[PortraitSlot]
  readonly slot: PortraitSlot
  readonly amount_milli: string
}

export interface ShopReceiptPage {
  readonly rows: readonly ShopReceipt[]
  readonly before: number | null
  readonly next: number | null
}

export async function readShopReceipts(keeper: string, before: number | null, signal: AbortSignal) {
  const cursor = before === null ? '' : `?before_seq=${before}`
  const result = await apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/shop-receipts${cursor}`, {
    signal,
    cache: 'no-store',
    decode(raw): ShopReceiptPage {
      const inventory = decode(raw)
      if (inventory.keeper !== keeper) throw new Error('다른 Keeper의 구매 영수증입니다.')
      let previous = before ?? Infinity
      const rows = inventory.receipts.map(row => {
        const slot = PORTRAIT_SLOTS.find(candidate => isPortraitItem(candidate, row.item))
        if (!slot || !isPortraitItem(slot, row.item)
          || !Number.isSafeInteger(row.seq) || row.seq < 1 || row.seq >= previous) {
          throw new Error('구매 영수증을 확인할 수 없습니다.')
        }
        previous = row.seq
        return { ...row, slot, item: row.item }
      })
      const next = inventory.next_before_seq
      if (next !== null && (next < 1 || next !== rows.at(-1)?.seq)) {
        throw new Error('구매 영수증의 다음 페이지를 확인할 수 없습니다.')
      }
      return { rows, before, next }
    },
  })
  if (!result.ok && result.error.status === 503 && result.error.message === 'candle_receipts_rebuilding') {
    return { ok: false as const, error: { ...result.error, message: '영수증 이력을 복구하고 있습니다.' } }
  }
  return result
}
