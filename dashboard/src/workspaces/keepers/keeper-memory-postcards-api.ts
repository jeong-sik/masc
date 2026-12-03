import { apiGet, apiMutate } from '../../core/transport'
import { Schema } from '../../lib/wire-schema'

export const ordinaryMemoryIdPattern = /^sha256:[0-9a-f]{64}$/

const VersionId = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/))
const Inventory = Schema.Struct({
  selected_version_id: Schema.NullOr(VersionId),
  versions: Schema.Array(Schema.Struct({ version_id: VersionId })),
})
const parseInventory = Schema.decodeUnknownSync(Inventory, { onExcessProperty: 'error' })

function decodeInventory(raw: unknown) {
  const inventory = parseInventory(raw)
  const ids = new Set(inventory.versions.map(v => v.version_id))
  if (ids.size !== inventory.versions.length
    || (inventory.selected_version_id !== null && !ids.has(inventory.selected_version_id))) {
    throw new Error('기억 엽서의 판본 목록을 확인할 수 없습니다.')
  }
  return inventory
}

export function memoryPostcardsPath(keeper: string, memoryId: string) {
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/${encodeURIComponent(memoryId)}/postcards`
}

export function readMemoryPostcards(path: string, signal: AbortSignal) {
  return apiGet(path, { signal, cache: 'no-store', decode: decodeInventory })
}

export type PostcardAction = 'draw' | 'select'

export function writeMemoryPostcard(path: string, action: PostcardAction, id: string, signal: AbortSignal) {
  return apiMutate('POST', action === 'draw' ? path : `${path}/selected`, { version_id: id }, {
    signal,
    cache: 'no-store',
    decode(raw) {
      const inventory = decodeInventory(raw)
      if (action === 'select' ? inventory.selected_version_id !== id : !inventory.versions.some(v => v.version_id === id)) {
        throw new Error('요청한 엽서 판본을 확인할 수 없습니다.')
      }
      return inventory
    },
  })
}
