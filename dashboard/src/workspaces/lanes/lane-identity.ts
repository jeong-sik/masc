/**
 * A patch's identity on `Lanes -> 패치베이`: the kind and the cover a person chose,
 * procedural `poster-<hex>` slugs and cover validation. Nothing here reads the
 * patch's words.
 *
 * Pure TypeScript, zero unsafe `as T` wire casts, 100% plain Korean labels,
 * and strict CSP-safe cover validation matching `lib/patchbay/patchbay_toml.ml`.
 */

import type { PatchbayPatch } from './patchbay-model'

export type LaneArchetype = 'goal' | 'pipeline' | 'watch' | 'solo'

/**
 * A patch's kind is a label a person chose: the `archetype` its TOML holds. Nothing guesses it, and the signal
 * flow never reads it. One name per value is used on every screen.
 */
export interface LaneArchetypeMeta {
  readonly id: LaneArchetype
  readonly label: string
  readonly description: string
}

export const LANE_ARCHETYPES: readonly LaneArchetypeMeta[] = [
  {
    id: 'goal',
    label: '목표 캠페인',
    description: '목표 달성을 중심으로 그룹·작업을 묶는 흐름',
  },
  {
    id: 'pipeline',
    label: '그룹 파이프라인',
    description: '여러 그룹·모듈을 거쳐 전달·검수하는 흐름',
  },
  {
    id: 'watch',
    label: '신호 반응',
    description: 'Add-on·도구 신호를 받아 움직이는 흐름',
  },
  {
    id: 'solo',
    label: '단독 작업',
    description: '단일 담당자가 자율적으로 처리하는 흐름',
  },
] as const

export const LANE_ARCHETYPE_META: Readonly<Record<LaneArchetype, LaneArchetypeMeta>> = {
  goal: LANE_ARCHETYPES[0]!,
  pipeline: LANE_ARCHETYPES[1]!,
  watch: LANE_ARCHETYPES[2]!,
  solo: LANE_ARCHETYPES[3]!,
}

/** The covers the dashboard ships, in the order the picker shows them. */
export const BUILT_IN_COVER_SLUGS = [
  'it-studio',
  'publishing-house',
  'music-studio',
  'goal-campaign',
  'security-vault',
  'radar-telemetry',
  'data-prism',
  'design-atelier',
  'incident-rescue',
  'knowledge-archive',
  'schedule-chronos',
  'solo-workbench',
] as const

export type BuiltInCoverSlug = (typeof BUILT_IN_COVER_SLUGS)[number]

const BUILT_IN_COVER_SET: ReadonlySet<string> = new Set(BUILT_IN_COVER_SLUGS)

export function isLaneArchetype(raw: string): raw is LaneArchetype {
  return raw === 'goal' || raw === 'pipeline' || raw === 'watch' || raw === 'solo'
}

export function parseLaneArchetype(raw: string | null | undefined): LaneArchetype | null {
  if (typeof raw !== 'string') return null
  const normalized = raw.trim().toLowerCase()
  return isLaneArchetype(normalized) ? normalized : null
}

export function isBuiltInCoverSlug(raw: string): raw is BuiltInCoverSlug {
  return BUILT_IN_COVER_SET.has(raw)
}

const COVER_SLUG_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/
const COVER_PATH_RE = /^\/[A-Za-z0-9._/-]+$/
const POSTER_SLUG_RE = /^poster-[a-z0-9]{1,16}$/

/** Matches procedural seed-based Bauhaus poster cover slugs (valid under `Patchbay_toml.validate_cover`). */
export function isPosterCoverSlug(raw: string | null | undefined): raw is `poster-${string}` {
  return typeof raw === 'string' && POSTER_SLUG_RE.test(raw)
}

let posterRerollCounter = 0

/** Generates a fresh 6-char hex procedural poster slug guaranteed distinct from `prevCover`. */
export function nextPosterCoverSlug(
  prevCover: string | null | undefined,
  baseSeed: string,
  salt?: number,
): `poster-${string}` {
  posterRerollCounter = (posterRerollCounter + 1) >>> 0
  let step = salt ?? ((Date.now() ^ (posterRerollCounter * 0x9e3779b1)) >>> 0)
  for (let attempt = 0; attempt < 8; attempt += 1) {
    const h = hashLaneSeed(`${baseSeed}::${prevCover ?? ''}::${step}::${attempt}`)
    const hex = (h & 0xffffff).toString(16).padStart(6, '0')
    const candidate: `poster-${string}` = `poster-${hex}`
    if (candidate !== prevCover) return candidate
    step = (step + 1) >>> 0
  }
  return 'poster-1a2b3c'
}

/**
 * Mirrors strict `Patchbay_toml` CSP-safe `cover` rules (`img-src 'self' data:;`):
 * - (a) lowercase slug `[a-z0-9]+(-[a-z0-9]+)*` (len 1..64), OR
 * - (b) same-origin root-relative path `^/[A-Za-z0-9._/-]+$` (len 2..256),
 *   rejecting `//`, `..` path segments, URL schemes, whitespace, and control chars.
 */
export function isValidLaneCover(raw: string): boolean {
  if (raw.length === 0) return false
  if (raw.startsWith('/')) {
    if (raw.length < 2 || raw.length > 256) return false
    if (!COVER_PATH_RE.test(raw)) return false
    if (raw.includes('//')) return false
    const segments = raw.split('/')
    for (const seg of segments) {
      if (seg === '..') return false
    }
    return true
  }
  if (raw.length > 64) return false
  return COVER_SLUG_RE.test(raw)
}

export function normalizeLaneCover(raw: string | null | undefined): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (trimmed.length === 0) return null
  return isValidLaneCover(trimmed) ? trimmed : null
}

/** Deterministic unsigned 32-bit FNV-1a hash for visual variety across sibling lanes. */
export function hashLaneSeed(seed: string): number {
  let h = 0x811c9dc5
  for (let i = 0; i < seed.length; i += 1) {
    h ^= seed.charCodeAt(i)
    h = Math.imul(h, 0x01000193)
  }
  return h >>> 0
}

/** The composition a generated poster draws for a kind. A patch nobody gave a kind draws the pipeline's. */
export function defaultCoverThemeForArchetype(archetype: LaneArchetype | null): BuiltInCoverSlug {
  switch (archetype) {
    case 'goal':
      return 'goal-campaign'
    case 'pipeline':
    case null:
      return 'it-studio'
    case 'watch':
      return 'radar-telemetry'
    case 'solo':
      return 'solo-workbench'
  }
}

export interface ResolvedPatchIdentity {
  /** The kind the patch TOML holds; null when it holds none. */
  readonly archetype: LaneArchetype | null
  /** The cover the patch TOML holds; null when it holds none, and the head then draws the patch's own poster. */
  readonly cover: string | null
  readonly hasOverride: boolean
}

export function resolvePatchIdentity(patch: PatchbayPatch): ResolvedPatchIdentity {
  const archetype = parseLaneArchetype(patch.archetype ?? null)
  const cover = normalizeLaneCover(patch.cover ?? null)
  return { archetype, cover, hasOverride: archetype !== null || cover !== null }
}
