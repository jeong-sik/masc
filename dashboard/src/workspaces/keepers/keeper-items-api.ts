/** The items a Keeper can wear, and its portrait with one tried on. Only the
 *  Keeper itself buys and equips, with its tools: no person's request does. */

import type { Result } from '../../lib/result'
import { type ApiError, apiGet } from '../../core/transport'
import {
  isKeeperEquipment,
  isPortraitItem,
  isPortraitSlot,
  type KeeperEquipment,
  type KeeperPortraitStyle,
  type KeeperScene,
  readKeeperPortrait,
} from '../../lib/keeper-portrait'
import type { KeeperCatalogItem, KeeperItemsData } from './types'
import { isRecord } from '../../lib/type-guards'

/**
 * Builds the portrait preview URL matching live OCaml server contract:
 * - `preview`: single bare portrait item ID (`Keeper_portrait_item.of_id`, e.g. `?size=256&preview=crown`)
 * - `style`: an optional rendering override. Omit for the Keeper's generated style.
 * - `expected_equipment`: complete slot map (`Keeper_portrait_equipment.of_json`)
 */
export function buildPortraitPreviewUrl(
  keeper: string,
  size = 256,
  previewItemId?: string | null,
  expectedEquipment?: KeeperEquipment | null,
  style?: KeeperPortraitStyle | null,
  scene?: KeeperScene | null,
): string {
  const params = new URLSearchParams({ size: String(size) })
  const trimmedPreview = typeof previewItemId === 'string' ? previewItemId.trim() : ''
  if (trimmedPreview.length > 0) {
    params.set('preview', trimmedPreview)
  }
  if (style != null) params.set('style', style)
  if (scene != null) params.set('scene', scene)
  if (expectedEquipment) {
    params.set('expected_equipment', JSON.stringify(expectedEquipment))
  }
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/portrait.png?${params.toString()}`
}

export function fetchKeeperItemsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperItemsData, ApiError>> {
  return apiGet<KeeperItemsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/items`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || raw.keeper !== keeper) throw new Error('Keeper 아이템 응답을 확인할 수 없습니다.')
        const status = raw.status
        if (status === 'off') return { status, portrait: readKeeperPortrait(raw.portrait) }
        if (status === 'disabled' && typeof raw.reason === 'string') {
          return { status, reason: raw.reason, portrait: readKeeperPortrait(raw.portrait) }
        }
        if (status !== 'ready' || !isKeeperEquipment(raw.equipment) || !Array.isArray(raw.owned_items)
          || !raw.owned_items.every((id): id is string => typeof id === 'string')
          || !Array.isArray(raw.catalog) || typeof raw.balance_milli !== 'string' || !/^\d+$/.test(raw.balance_milli)) {
          throw new Error('Keeper 지갑 응답을 확인할 수 없습니다.')
        }
        const catalog: KeeperCatalogItem[] = raw.catalog.map((item: unknown) => {
          if (!isRecord(item) || !isPortraitSlot(item.slot) || !isPortraitItem(item.slot, item.id)) throw new Error('알 수 없는 장신구입니다.')
          const { id, slot, price_status } = item
          if (price_status === 'unpriced') return { id, slot, price_status, price_milli: null }
          if (price_status === 'priced' && typeof item.price_milli === 'string' && /^\d+$/.test(item.price_milli)) {
            return { id, slot, price_status, price_milli: item.price_milli }
          }
          throw new Error('장신구 가격을 확인할 수 없습니다.')
        })
        return {
          status,
          equipment: raw.equipment,
          balance_milli: raw.balance_milli,
          owned_items: raw.owned_items,
          catalog,
        }
      },
    },
  )
}
