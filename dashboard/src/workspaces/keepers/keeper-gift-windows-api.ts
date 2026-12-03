import { apiGet } from '../../core/transport'
import { isPortraitItem, PORTRAIT_SLOTS, type KeeperEquipment, type PortraitSlot } from '../../lib/keeper-portrait'
import { Schema } from '../../lib/wire-schema'

const Receipt = Schema.Struct({
  seq: Schema.NonNegativeInt,
  role: Schema.Literal('giver', 'recipient'),
  from_keeper: Schema.String,
  to_keeper: Schema.String,
  item: Schema.String,
  at: Schema.String,
})

const parse = Schema.decodeUnknownSync(
  Schema.Struct({ keeper: Schema.String, gifts: Schema.Array(Receipt) }),
  { onExcessProperty: 'error' },
)

type ParsedReceipt = Schema.Schema.Type<typeof Receipt>
export interface GiftWindowReceipt extends Omit<ParsedReceipt, 'item'> {
  readonly item: KeeperEquipment[PortraitSlot]
}

function giftItem(item: string): item is KeeperEquipment[PortraitSlot] {
  return PORTRAIT_SLOTS.some(slot => isPortraitItem(slot, item))
}

export function readGiftWindows(keeper: string, signal: AbortSignal, seq?: number) {
  const path = `/api/v1/keepers/${encodeURIComponent(keeper)}/gift-windows`
  return apiGet(seq === undefined ? path : `${path}?seq=${seq}`, {
    cache: 'no-store', signal,
    decode(raw): GiftWindowReceipt[] {
      const inventory = parse(raw)
      if (inventory.keeper !== keeper) throw new Error('다른 Keeper의 선물 기록입니다.')
      const seen = new Set<number>()
      return inventory.gifts.map(gift => {
        const { from_keeper, to_keeper, item } = gift
        const at = Date.parse(gift.at)
        if (!Number.isSafeInteger(gift.seq) || gift.seq < 1 || seen.has(gift.seq)
          || (seq !== undefined && gift.seq !== seq)
          || !from_keeper || !to_keeper || from_keeper === to_keeper
          || (gift.role === 'giver' ? from_keeper : to_keeper) !== keeper
          || !giftItem(item) || !Number.isFinite(at)
          || new Date(at).toISOString().replace('.000Z', 'Z') !== gift.at) {
          throw new Error('선물 기록을 확인할 수 없습니다.')
        }
        seen.add(gift.seq)
        return { ...gift, item }
      })
    },
  })
}
