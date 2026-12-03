export type KeeperScene = 'chapel' | 'eclipse'
export type KeeperPortraitStyle = 'classic' | 'gothic' | 'gore'

export const EQUIPMENT_IDS = {
  face: ['bare_face', 'glasses', 'shades', 'eye_patch', 'plaster', 'freckles', 'beard', 'monocle'],
  neck: ['bare_neck', 'scarf', 'bow_tie', 'medal', 'pearl_collar'],
  head: ['bare_head', 'bow', 'crown', 'beanie', 'beret', 'sprout'],
  hand: ['empty_hand', 'book', 'mug', 'quill', 'lantern', 'hourglass'],
  base: ['no_dish', 'dish_gilt', 'dish_silver', 'dish_oak', 'dish_jade', 'dish_porcelain'],
  back: ['bare_back', 'leaf_wings', 'moth_wings', 'satchel'],
} as const

export type PortraitSlot = keyof typeof EQUIPMENT_IDS
export const PORTRAIT_SLOTS = Object.keys(EQUIPMENT_IDS) as PortraitSlot[]

export function isPortraitSlot(value: unknown): value is PortraitSlot {
  return typeof value === 'string' && Object.hasOwn(EQUIPMENT_IDS, value)
}

export type KeeperEquipment = {
  readonly [Slot in keyof typeof EQUIPMENT_IDS]: typeof EQUIPMENT_IDS[Slot][number]
}
export const PORTRAIT_ITEM_LABELS: Record<KeeperEquipment[PortraitSlot], string> = {
  bare_face: '없음', glasses: '안경', shades: '선글라스', eye_patch: '안대', plaster: '반창고',
  freckles: '주근깨', beard: '수염', monocle: '외알안경',
  bare_neck: '없음', scarf: '목도리', bow_tie: '나비넥타이', medal: '메달', pearl_collar: '진주 목걸이',
  bare_head: '없음', bow: '리본', crown: '왕관', beanie: '비니', beret: '베레모', sprout: '새싹',
  empty_hand: '없음', book: '책', mug: '머그잔', quill: '깃펜', lantern: '등불', hourglass: '모래시계',
  no_dish: '없음', dish_gilt: '금빛 받침', dish_silver: '은빛 받침', dish_oak: '참나무 받침',
  dish_jade: '옥 받침', dish_porcelain: '도자기 받침',
  bare_back: '없음', leaf_wings: '나뭇잎 날개', moth_wings: '나방 날개', satchel: '어깨 가방',
}

export function isPortraitItem(slot: PortraitSlot, value: unknown): value is KeeperEquipment[PortraitSlot] {
  return value !== EQUIPMENT_IDS[slot][0] && member<string>(EQUIPMENT_IDS[slot], value)
}

export type KeeperPortraitReading =
  | { readonly state: 'ready'; readonly equipment: KeeperEquipment }
  | { readonly state: 'unavailable'; readonly reason: string }

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
function fields(value: Record<string, unknown>, names: readonly string[]): boolean {
  return Object.keys(value).length === names.length && names.every(name => Object.hasOwn(value, name))
}
function member<Id extends string>(ids: readonly Id[], value: unknown): value is Id {
  return typeof value === 'string' && ids.some(id => id === value)
}
export function isKeeperEquipment(value: unknown): value is KeeperEquipment {
  return record(value) && fields(value, PORTRAIT_SLOTS)
    && PORTRAIT_SLOTS.every(slot => member<string>(EQUIPMENT_IDS[slot], value[slot]))
}

/** A malformed portrait is not a producer-declared unavailable row. */
export function isKeeperPortraitReading(value: unknown): value is KeeperPortraitReading {
  if (!record(value) || !Object.hasOwn(value, 'state')) return false
  switch (value.state) {
    case 'unavailable': return fields(value, ['state', 'reason'])
      && typeof value.reason === 'string' && value.reason.trim().length > 0
    case 'ready': return fields(value, ['state', 'equipment']) && isKeeperEquipment(value.equipment)
    default: return false
  }
}

export function readKeeperPortrait(value: unknown): KeeperPortraitReading {
  if (!isKeeperPortraitReading(value)) {
    return Object.freeze({ state: 'unavailable', reason: 'Portrait observation missing or malformed' })
  }
  return value.state === 'ready'
    ? Object.freeze({ state: 'ready', equipment: Object.freeze({ ...value.equipment }) })
    : Object.freeze({ state: 'unavailable', reason: value.reason })
}
export function keeperEquipmentKey(equipment: KeeperEquipment): string {
  return JSON.stringify(PORTRAIT_SLOTS.map(slot => equipment[slot]))
}
