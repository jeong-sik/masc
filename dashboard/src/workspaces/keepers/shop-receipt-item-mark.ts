import { html } from '../../lib/html'
import type { EQUIPMENT_IDS, KeeperEquipment, PortraitSlot } from '../../lib/keeper-portrait'
import marks from '../../assets/candle/shop-receipt-items.webp'

type EquipmentId = KeeperEquipment[PortraitSlot]
type EmptySlot = (typeof EQUIPMENT_IDS)[PortraitSlot][0]
type ShopItem = Exclude<EquipmentId, EmptySlot>

// Positions in the printed sheet, independent of catalog prices or sorting.
// Each mark uses its accessory's shape and Gothic pigments from Keeper_portrait_draw.
const cells: Partial<Record<EquipmentId, number>> = {
  beanie: 0, beard: 1, beret: 2, book: 3, bow: 4, bow_tie: 5,
  crown: 6, dish_gilt: 7, dish_jade: 8, dish_oak: 9, dish_porcelain: 10, dish_silver: 11,
  eye_patch: 12, freckles: 13, glasses: 14, hourglass: 15, lantern: 16, leaf_wings: 17,
  medal: 18, monocle: 19, moth_wings: 20, mug: 21, pearl_collar: 22, plaster: 23,
  quill: 24, satchel: 25, scarf: 26, shades: 27, sprout: 28,
} satisfies Record<ShopItem, number>

export function ShopReceiptItemMark({ item }: { readonly item: EquipmentId }) {
  const cell = cells[item]
  if (cell === undefined) return null
  const columns = 6
  const rows = 5
  const x = ((cell % columns) / (columns - 1)) * 100
  const y = (Math.floor(cell / columns) / (rows - 1)) * 100
  return html`<span aria-hidden="true" className="kp-shop-item-mark" style=${{
    display: 'inline-block',
    aspectRatio: '1',
    backgroundImage: `url("${marks}")`,
    backgroundSize: `${columns * 100}% ${rows * 100}%`,
    backgroundPosition: `${x}% ${y}%`,
    backgroundRepeat: 'no-repeat',
  }}></span>`
}
