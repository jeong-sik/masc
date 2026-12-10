/**
 * Shared lane identity, 12-theme cover matching, sibling de-duplication,
 * procedural `poster-<hex>` slugs, cover validation, override persistence,
 * and 3-tier scale hierarchy unified across `Lanes -> 목록` and `Lanes -> 패치베이`.
 *
 * Pure TypeScript, zero unsafe `as T` wire casts, 100% plain Korean labels,
 * and strict CSP-safe cover validation matching `lib/patchbay/patchbay_toml.ml`.
 */

import type { WorkflowLaneCard } from './lanes-model'
import type { PatchbayGroup, PatchbayPatch } from './patchbay-model'

export type LaneArchetype = 'goal' | 'pipeline' | 'watch' | 'solo'

export type LaneTopicDomain = 'code' | 'editorial' | 'media' | 'ops' | 'research'

export type LaneScaleTier = 'flagship' | 'standard' | 'slim'

export type BuiltInCoverSlug =
  | 'it-studio'
  | 'publishing-house'
  | 'music-studio'
  | 'goal-campaign'
  | 'security-vault'
  | 'radar-telemetry'
  | 'data-prism'
  | 'design-atelier'
  | 'incident-rescue'
  | 'knowledge-archive'
  | 'schedule-chronos'
  | 'solo-workbench'

/**
 * A lane's kind is a label a person chose: on a card it is the value picked on this device, on a patch the
 * `archetype` its TOML holds. Nothing guesses it, and the signal flow never reads it. One name per value is used
 * on every screen.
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

export const LANE_TOPIC_LABELS: Readonly<Record<LaneTopicDomain, string>> = {
  code: '개발·배포',
  editorial: '출판·문서',
  media: '음악·미디어',
  ops: '관측·인프라',
  research: '탐색·분석',
}

export const LANE_TIER_LABELS: Readonly<Record<LaneScaleTier, string>> = {
  flagship: '대형',
  standard: '표준',
  slim: '슬림',
}

export const BUILT_IN_COVER_SLUGS: readonly BuiltInCoverSlug[] = [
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

/* ── 12-Theme Cover Auto-Matching ───────────────────────────────────── */

const COVER_THEME_KEYWORDS: readonly {
  readonly slug: BuiltInCoverSlug
  readonly ascii: readonly string[]
  readonly korean: readonly string[]
}[] = [
  {
    slug: 'security-vault',
    ascii: ['auth', 'rbac', 'security', 'secret', 'secrets', 'cve', 'audit', 'token', 'oauth', 'vault', 'csrf', 'csp', 'tls', 'acl', 'permission'],
    korean: ['보안', '인증', '권한', '감사', '시크릿', '토큰', '암호', '취약점'],
  },
  {
    slug: 'incident-rescue',
    ascii: ['hotfix', 'incident', 'alert', 'crash', 'recover', 'recovery', 'fix', 'bug', 'outage', 'rollback', 'triage', 'blocker', 'emergency', 'rescue'],
    korean: ['장애', '긴급', '핫픽스', '복구', '오류', '차단', '버그', '수정', '롤백', '대응'],
  },
  {
    slug: 'music-studio',
    ascii: ['music', 'audio', 'sound', 'stem', 'stems', 'synth', 'mix', 'mixing', 'master', 'mastering', 'track', 'song', 'beat', 'bass', 'bounce', 'remix', 'lufs', 'daw', 'podcast', 'tts'],
    korean: ['음악', '오디오', '사운드', '스템', '믹싱', '마스터링', '작곡', '신스', '트랙', '프레이즈', '바운스', '리믹스', '녹음', '음성'],
  },
  {
    slug: 'publishing-house',
    ascii: ['press', 'publish', 'publishing', 'book', 'doc', 'docs', 'write', 'writer', 'writers', 'draft', 'copy', 'proof', 'typeset', 'blog', 'article', 'report', 'changelog', 'guide', 'spec', 'manual', 'folio', 'editorial'],
    korean: ['출판', '원고', '교열', '교정', '조판', '인쇄', '편집', '집필', '문서', '기사', '가이드', '보고서', '명세', '번역', '표지', '출고', '초안'],
  },
  {
    slug: 'design-atelier',
    ascii: ['design', 'ui', 'ux', 'css', 'figma', 'layout', 'visual', 'tui', 'theme', 'style', 'typo', 'typography', 'component', 'icon', 'poster', 'canvas', 'atelier'],
    korean: ['디자인', '화면', '레이아웃', '테마', '스타일', '타이포', '컴포넌트', '시각', '아이콘', '팔레트'],
  },
  {
    slug: 'data-prism',
    ascii: ['data', 'analytics', 'metric', 'metrics', 'bench', 'benchmark', 'eval', 'sql', 'graphql', 'stats', 'chart', 'query', 'wkbl', 'score', 'dataset', 'prism', 'analyze', 'analysis'],
    korean: ['데이터', '통계', '분석', '벤치', '지표', '측정', '평가', '차트', '쿼리', '경기', '리서치', '연구'],
  },
  {
    slug: 'knowledge-archive',
    ascii: ['memory', 'wiki', 'neo4j', 'knowledge', 'kb', 'index', 'search', 'note', 'notes', 'archive', 'retro', 'recall', 'catalog', 'graph'],
    korean: ['지식', '메모리', '위키', '기억', '색인', '검색', '회고', '노트', '아카이브', '정리'],
  },
  {
    slug: 'schedule-chronos',
    ascii: ['cron', 'schedule', 'scheduled', 'daily', 'weekly', 'hourly', 'batch', 'timer', 'tick', 'digest', 'morning', 'nightly', 'periodic', 'chronos'],
    korean: ['정기', '스케줄', '예약', '크론', '배치', '주기', '아침', '일일', '주간', '매일', '매주'],
  },
  {
    slug: 'radar-telemetry',
    ascii: ['watch', 'patrol', 'radar', 'telemetry', 'health', 'infra', 'sse', 'monitor', 'uptime', 'observer', 'heartbeat', 'log', 'logs', 'poll', 'sync', 'sentry', 'ops', 'stall'],
    korean: ['관측', '모니터', '순찰', '패트롤', '헬스', '인프라', '상태', '감시', '로그', '점검', '동기화', '정체'],
  },
  {
    slug: 'it-studio',
    ascii: ['dev', 'code', 'build', 'builder', 'builders', 'ci', 'cd', 'deploy', 'release', 'repo', 'git', 'github', 'pr', 'merge', 'lint', 'test', 'qa', 'api', 'sdk', 'frontend', 'backend', 'sre', 'ocaml', 'dune', 'typescript', 'react', 'relay', 'app', 'ship', 'compile', 'review'],
    korean: ['개발', '배포', '코드', '리뷰', '빌드', '릴리스', '테스트', '검수', '앱', '구현', '기능', '컴파일', '프로덕트'],
  },
  {
    slug: 'goal-campaign',
    ascii: ['goal', 'campaign', 'milestone', 'roadmap', 'okr', 'kpi', 'launch', 'epic', 'initiative', 'target', 'quarter', 'sprint'],
    korean: ['목표', '캠페인', '마일스톤', '로드맵', '달성', '런칭', '분기', '스프린트'],
  },
  {
    slug: 'solo-workbench',
    ascii: ['solo', 'craft', 'workbench', 'sandbox', 'scratch', 'drafting', 'focus', 'personal'],
    korean: ['단독', '공방', '집중', '개인', '자율'],
  },
]

/** The theme a head falls back to when no keyword matches; a lane nobody gave a kind gets the development studio. */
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

/**
 * Classifies the strongest matching curated cover theme (`1 of 12`) from plain
 * Korean/English text fields, falling back cleanly to the chosen kind's default theme.
 */
export function detectLaneCoverTheme(
  archetype: LaneArchetype | null,
  texts: readonly (string | null | undefined)[],
): BuiltInCoverSlug {
  const joined = texts
    .filter((t): t is string => typeof t === 'string' && t.trim().length > 0)
    .join(' ')
    .toLowerCase()
  if (joined.length > 0) {
    const tokens = new Set(joined.split(/[^a-z0-9]+/).filter((t) => t.length > 0))
    let best: BuiltInCoverSlug | null = null
    let bestScore = 0
    for (const entry of COVER_THEME_KEYWORDS) {
      let score = 0
      for (const kw of entry.korean) {
        if (joined.includes(kw)) score += 2
      }
      for (const kw of entry.ascii) {
        if (tokens.has(kw)) score += 2
        else if (kw.length >= 5 && joined.includes(kw)) score += 1
      }
      if (score > bestScore) {
        bestScore = score
        best = entry.slug
      }
    }
    if (best !== null) return best
  }
  return defaultCoverThemeForArchetype(archetype)
}

/* ── 5-Topic Broad Domain Classifier (retained for accessibility/tags) ─ */

const TOPIC_ORDERED: readonly LaneTopicDomain[] = [
  'code',
  'editorial',
  'media',
  'ops',
  'research',
]

const TOPIC_KEYWORDS: readonly {
  readonly domain: LaneTopicDomain
  readonly ascii: readonly string[]
  readonly korean: readonly string[]
}[] = [
  {
    domain: 'media',
    ascii: [
      'music', 'audio', 'sound', 'stem', 'synth', 'mix', 'master', 'mastering',
      'track', 'song', 'beat', 'bass', 'bounce', 'remix', 'lufs', 'daw',
      'video', 'image', 'photo', 'voice', 'tts', 'podcast', 'media', 'studio',
    ],
    korean: [
      '음악', '오디오', '사운드', '스템', '믹싱', '마스터링', '작곡', '신스',
      '트랙', '프레이즈', '바운스', '리믹스', '영상', '미디어', '음성', '녹음',
    ],
  },
  {
    domain: 'editorial',
    ascii: [
      'press', 'publish', 'publishing', 'book', 'doc', 'docs', 'write', 'writer',
      'writers', 'draft', 'copy', 'edit', 'editor', 'proof', 'layout', 'typeset',
      'blog', 'article', 'report', 'changelog', 'guide', 'spec', 'manual', 'folio',
    ],
    korean: [
      '출판', '원고', '교열', '교정', '조판', '인쇄', '편집', '집필', '문서',
      '기사', '가이드', '보고서', '명세', '번역', '표지', '출고', '초안',
    ],
  },
  {
    domain: 'code',
    ascii: [
      'dev', 'code', 'build', 'builder', 'builders', 'ci', 'cd', 'deploy',
      'release', 'repo', 'git', 'github', 'pr', 'merge', 'lint', 'test', 'qa',
      'api', 'sdk', 'frontend', 'backend', 'sre', 'bug', 'fix', 'ocaml', 'dune',
      'typescript', 'react', 'graphql', 'relay', 'app', 'ship', 'compile', 'review',
    ],
    korean: [
      '개발', '배포', '코드', '리뷰', '빌드', '릴리스', '테스트', '검수',
      '버그', '수정', '앱', '구현', '기능', '프로덕트', '컴파일',
    ],
  },
  {
    domain: 'ops',
    ascii: [
      'watch', 'monitor', 'alert', 'health', 'metric', 'metrics', 'log', 'logs',
      'infra', 'cron', 'schedule', 'poll', 'sync', 'backup', 'audit', 'security',
      'patrol', 'sentry', 'uptime', 'observer', 'status', 'heartbeat', 'ops', 'stall',
    ],
    korean: [
      '관측', '모니터', '알림', '점검', '순찰', '예약', '동기화', '백업',
      '보안', '감사', '인프라', '상태', '헬스', '감시', '정체', '운영',
    ],
  },
  {
    domain: 'research',
    ascii: [
      'research', 'researcher', 'study', 'analyze', 'analysis', 'explore',
      'experiment', 'bench', 'benchmark', 'eval', 'survey', 'data', 'paper',
      'knowledge', 'kb', 'score', 'stats', 'wkbl', 'game', 'msx', 'discovery',
    ],
    korean: [
      '탐색', '분석', '연구', '조사', '실험', '벤치', '평가', '데이터',
      '지식', '통계', '경기', '요약', '발굴', '리서치',
    ],
  },
]

function scoreTopicKeywords(haystackLower: string, tokens: ReadonlySet<string>): LaneTopicDomain | null {
  let best: LaneTopicDomain | null = null
  let bestScore = 0
  for (const entry of TOPIC_KEYWORDS) {
    let score = 0
    for (const kw of entry.korean) {
      if (haystackLower.includes(kw)) score += 2
    }
    for (const kw of entry.ascii) {
      if (tokens.has(kw)) score += 2
      else if (kw.length >= 5 && haystackLower.includes(kw)) score += 1
    }
    if (score > bestScore) {
      bestScore = score
      best = entry.domain
    }
  }
  return best
}

export function detectLaneTopicDomain(seed: string, texts: readonly (string | null | undefined)[]): LaneTopicDomain {
  const joined = texts
    .filter((t): t is string => typeof t === 'string' && t.trim().length > 0)
    .join(' ')
    .toLowerCase()
  if (joined.length > 0) {
    const tokens = new Set(joined.split(/[^a-z0-9]+/).filter((t) => t.length > 0))
    const matched = scoreTopicKeywords(joined, tokens)
    if (matched !== null) return matched
  }
  return TOPIC_ORDERED[hashLaneSeed(seed) % TOPIC_ORDERED.length]!
}

function collectWorkflowLaneTexts(card: WorkflowLaneCard): readonly string[] {
  return [
    card.title,
    ...card.groups,
    ...card.runIds,
    ...card.goals.map((g) => g.title),
    ...card.modules.map((m) => `${m.title} ${m.installationId ?? ''}`),
    ...card.keepers.map((k) => k.name),
    ...card.tasks.slice(0, 6).map((t) => t.title),
  ]
}

export function detectWorkflowLaneTopic(card: WorkflowLaneCard): LaneTopicDomain {
  return detectLaneTopicDomain(`${card.id}::${card.title}`, collectWorkflowLaneTexts(card))
}

export function detectWorkflowLaneCoverTheme(
  card: WorkflowLaneCard,
  archetype: LaneArchetype | null,
): BuiltInCoverSlug {
  const texts = collectWorkflowLaneTexts(card)
  const detected = detectLaneCoverTheme(archetype, texts)
  if (
    detected === defaultCoverThemeForArchetype(archetype)
    && archetype === 'watch'
    && card.schedules.length > 0
    && card.modules.length === 0
  ) {
    return 'schedule-chronos'
  }
  return detected
}

function collectPatchTexts(patch: PatchbayPatch, groups: readonly PatchbayGroup[]): readonly string[] {
  const refGroupIds = collectPatchGroupIds(patch)
  const refGroups = groups.filter((g) => refGroupIds.has(g.id))
  return [
    patch.id,
    patch.name,
    patch.description,
    ...refGroups.map((g) => `${g.id} ${g.name} ${g.description}`),
    ...patch.cables.slice(0, 12).map((c) => `${c.fromJack} ${c.toJack}`),
  ]
}

export function detectPatchTopic(patch: PatchbayPatch, groups: readonly PatchbayGroup[]): LaneTopicDomain {
  if (patch.cover === 'it-studio' || patch.cover === 'incident-rescue') return 'code'
  if (patch.cover === 'publishing-house') return 'editorial'
  if (patch.cover === 'music-studio' || patch.cover === 'design-atelier') return 'media'
  if (patch.cover === 'security-vault' || patch.cover === 'radar-telemetry' || patch.cover === 'schedule-chronos') return 'ops'
  if (patch.cover === 'data-prism' || patch.cover === 'knowledge-archive') return 'research'
  return detectLaneTopicDomain(`${patch.id}::${patch.name}`, collectPatchTexts(patch, groups))
}

export function detectPatchCoverTheme(
  patch: PatchbayPatch,
  groups: readonly PatchbayGroup[],
  archetype: LaneArchetype | null,
): BuiltInCoverSlug {
  if (typeof patch.cover === 'string' && isBuiltInCoverSlug(patch.cover)) {
    return patch.cover
  }
  return detectLaneCoverTheme(archetype, collectPatchTexts(patch, groups))
}

function collectPatchGroupIds(patch: PatchbayPatch): ReadonlySet<string> {
  const ids = new Set<string>()
  const extract = (addr: string) => {
    if (!addr.startsWith('group:')) return
    const rest = addr.slice('group:'.length)
    const dot = rest.indexOf('.')
    const gid = (dot >= 0 ? rest.slice(0, dot) : rest).trim()
    if (gid.length > 0) ids.add(gid)
  }
  for (const c of patch.cables) {
    extract(c.fromJack)
    extract(c.toJack)
  }
  for (const ins of patch.inserts) {
    extract(ins.scope)
  }
  return ids
}

function collectPatchKeeperNames(patch: PatchbayPatch): ReadonlySet<string> {
  const names = new Set<string>()
  const extract = (addr: string) => {
    if (!addr.startsWith('keeper:')) return
    const rest = addr.slice('keeper:'.length)
    const dot = rest.indexOf('.')
    const k = (dot >= 0 ? rest.slice(0, dot) : rest).trim()
    if (k.length > 0) names.add(k)
  }
  for (const c of patch.cables) {
    extract(c.fromJack)
    extract(c.toJack)
  }
  for (const ins of patch.inserts) {
    extract(ins.scope)
  }
  return names
}

function collectPatchGoalIds(patch: PatchbayPatch, groups: readonly PatchbayGroup[]): ReadonlySet<string> {
  const goals = new Set<string>()
  const refGroups = collectPatchGroupIds(patch)
  for (const g of groups) {
    if (refGroups.has(g.id)) {
      for (const gid of g.goals) goals.add(gid)
    }
  }
  const scanGate = (gate: string | null) => {
    if (!gate) return
    const matches = gate.matchAll(/goal_phase:([^=,\s)]+)=/g)
    for (const m of matches) {
      if (m[1]) goals.add(m[1])
    }
  }
  for (const c of patch.cables) {
    if (c.whenFilter.startsWith('goal:')) {
      const gid = c.whenFilter.slice('goal:'.length).trim()
      if (gid.length > 0) goals.add(gid)
    }
    scanGate(c.gate)
  }
  for (const u of patch.utilities) scanGate(u.gate)
  for (const ins of patch.inserts) scanGate(ins.gate)
  return goals
}

function patchHasDirectGoalSignal(patch: PatchbayPatch): boolean {
  for (const c of patch.cables) {
    if (c.fromJack.startsWith('domain:goals.')) return true
    if (c.whenFilter.startsWith('goal:')) return true
    if (c.gate && c.gate.includes('goal_phase:')) return true
  }
  for (const u of patch.utilities) {
    if (u.gate && u.gate.includes('goal_phase:')) return true
  }
  for (const ins of patch.inserts) {
    if (ins.gate && ins.gate.includes('goal_phase:')) return true
  }
  return false
}

/**
 * How many groups and Keepers a patch names. Two or more hand work from one owner to
 * another, so the head of such a patch never folds to `slim` (one owner working alone).
 */
function countPatchParticipants(patch: PatchbayPatch): number {
  return collectPatchGroupIds(patch).size + collectPatchKeeperNames(patch).size
}

/** A lane that is only waiting (`standby`) or idle (`dormant`): the list draws it under the quiet lanes. */
export function isQuietLane(card: Pick<WorkflowLaneCard, 'flowPulse'>): boolean {
  return card.flowPulse === 'standby' || card.flowPulse === 'dormant'
}

/**
 * 3-tier scale hierarchy for `Lanes -> 목록` workflow cards, read from what the lane is doing
 * and never from its kind:
 * - `slim` (슬림): a quiet lane (`standby` or `dormant` pulse) with zero blockers, zero
 *   `waitingUnavailable` errors, and not currently focused folds into one row.
 * - `flagship` (대형): a lane that moves with three or more Keepers or two or more groups.
 * - `standard` (표준): every other moving lane — urgent/running/blocked/attention/focused
 *   lanes are never folded.
 */
export function classifyWorkflowLaneScaleTier(
  card: WorkflowLaneCard,
  focusedLaneId: string | null = null,
): LaneScaleTier {
  const allWaitingAvailable = card.keepers.every((k) => k.waitingUnavailable === null)
  if (isQuietLane(card) && card.blockers.length === 0 && allWaitingAvailable && focusedLaneId !== card.id) {
    return 'slim'
  }
  if (card.keepers.length >= 3 || card.groups.length >= 2) return 'flagship'
  return 'standard'
}

/**
 * 3-tier scale hierarchy for a `Lanes -> 패치베이` patch, read with the kind its TOML holds
 * (or a preset declares). A patch with no kind meets no kind clause.
 */
export function classifyPatchScaleTier(
  patch: PatchbayPatch,
  groups: readonly PatchbayGroup[],
  archetype: LaneArchetype | null,
): LaneScaleTier {
  const refGroupIds = collectPatchGroupIds(patch)
  const hasGoalLink = patchHasDirectGoalSignal(patch) || collectPatchGoalIds(patch, groups).size > 0
  if (
    refGroupIds.size >= 2
    || (archetype === 'goal' && patch.cables.length >= 2)
    || (hasGoalLink && patch.cables.length >= 3)
  ) {
    return 'flagship'
  }
  if (
    (archetype === 'watch' || archetype === 'solo')
    && countPatchParticipants(patch) <= 1
    && patch.utilities.length === 0
    && patch.cables.length <= 2
  ) {
    return 'slim'
  }
  return 'standard'
}

/* ── Picks Saved Under a Lane's Members, per Workspace in localStorage ── */

/**
 * Where this device keeps the picks. A tab still running the build before ordered picks writes its own
 * layout under the key that build used, so it cannot overwrite these.
 */
export const LANE_HEAD_OVERRIDES_STORAGE_KEY = 'masc.lanes.headPicks.v2'

/** The layout of the stored picks. Picks stored in another layout are not read: picking again saves them anew. */
const LANE_HEAD_PICKS_LAYOUT = 2

/** One decision on one field: the value picked, null when cleared, and its place among the picks made on this device. */
export interface LaneHeadDecision<T> {
  readonly value: T | null
  readonly seq: number
}

/** What one member of a lane holds: the last kind and cover decided on a card it was in. */
export interface LaneHeadOverride {
  readonly archetype?: LaneHeadDecision<LaneArchetype>
  readonly cover?: LaneHeadDecision<string>
}

export type LaneHeadOverrideMap = Readonly<Record<string, LaneHeadOverride>>

/** The kind and cover a card shows; null where nobody picked one. */
export interface LaneHeadPick {
  readonly archetype: LaneArchetype | null
  readonly cover: string | null
}

/** What one pick sets: a field left out keeps what each member holds, and null clears the field. */
export interface LaneHeadPickChange {
  readonly archetype?: LaneArchetype | null
  readonly cover?: string | null
}

/**
 * The keys a pick on this card is saved under: each Goal, Add-on run, Keeper, module and schedule of the
 * lane. A lane has no name of its own: its id is made from its first Goal, run, Keeper, module or
 * schedule, so a Goal joining or a Keeper leaving changes it. A pick saved under every member stays while
 * any of them stays in the lane. Groups are not members, since two lanes can share a group. A card with
 * none of these goes by its id.
 */
export function laneMemberKeys(card: WorkflowLaneCard): readonly string[] {
  return laneMembersByKind(card).flat()
}

/**
 * The member keys by kind, in the order the lane id is made from (`lanes-model.ts`): Goals, Add-on
 * runs, Keepers, modules, schedules. A card with none of these has one kind, its id.
 */
function laneMembersByKind(card: WorkflowLaneCard): readonly (readonly string[])[] {
  const byName = (prefix: string, names: readonly string[]) =>
    [...names].sort((a, b) => a.localeCompare(b)).map((name) => `${prefix}:${name}`)
  const kinds = [
    byName('goal', card.goals.map((goal) => goal.id)),
    byName('run', card.runIds),
    byName('keeper', card.keepers.map((keeper) => keeper.name)),
    byName('mod', card.modules.map((mod) => mod.id)),
    byName('sched', card.schedules.map((row) => row.scheduleId)),
  ]
  return kinds.some((keys) => keys.length > 0) ? kinds : [[card.id]]
}

/**
 * The value one field shows on a card. A decision is held by the members it was saved under until a
 * later pick on a member replaces it there. For each decision, the card counts its own members that
 * hold it, kind by kind in the order the lane id is made from: Goals, then runs, Keepers, modules and
 * schedules. The decision held by more Goals shows, then by more runs, and so on; of equals, the latest.
 * A member that joined after the pick holds nothing and counts for no decision.
 *
 * So a Keeper that leaves, moves in or takes over a Goal's next Task does not move the pick of a lane
 * whose Goal holds it, and a pick changed or cleared on the rest of a lane while one member was away
 * wins when it comes back. When lanes join, the pick held by more of their Goals shows, even over a
 * pick made before the lane had a Goal.
 */
function fieldPick<T>(
  overrides: LaneHeadOverrideMap,
  membersByKind: readonly (readonly string[])[],
  decisionOf: (entry: LaneHeadOverride) => LaneHeadDecision<T> | undefined,
): T | null {
  const shared = new Map<number, { readonly decision: LaneHeadDecision<T>; readonly byKind: number[] }>()
  membersByKind.forEach((keys, kind) => {
    for (const key of keys) {
      const entry = overrides[key]
      const decision = entry === undefined ? undefined : decisionOf(entry)
      if (decision === undefined) continue
      const known = shared.get(decision.seq)
      const tally = known ?? { decision, byKind: membersByKind.map(() => 0) }
      tally.byKind[kind] = (tally.byKind[kind] ?? 0) + 1
      if (known === undefined) shared.set(decision.seq, tally)
    }
  })
  let best: { readonly decision: LaneHeadDecision<T>; readonly byKind: readonly number[] } | undefined
  for (const tally of shared.values()) {
    if (best === undefined || sharesMore(tally.byKind, best.byKind, tally.decision.seq > best.decision.seq)) best = tally
  }
  return best?.decision.value ?? null
}

/** Whether a decision is held by more of the card's members than another, kind by kind; `later` decides equals. */
function sharesMore(byKind: readonly number[], than: readonly number[], later: boolean): boolean {
  for (let kind = 0; kind < byKind.length; kind += 1) {
    const mine = byKind[kind] ?? 0
    const theirs = than[kind] ?? 0
    if (mine !== theirs) return mine > theirs
  }
  return later
}

/** The kind and cover this card shows; see `fieldPick` for which decision each field takes. */
export function laneHeadPickOf(overrides: LaneHeadOverrideMap, card: WorkflowLaneCard): LaneHeadPick {
  const membersByKind = laneMembersByKind(card)
  return {
    archetype: fieldPick(overrides, membersByKind, (entry) => entry.archetype),
    cover: fieldPick(overrides, membersByKind, (entry) => entry.cover),
  }
}

function lastPickSeq(overrides: LaneHeadOverrideMap): number {
  let last = 0
  for (const entry of Object.values(overrides)) {
    last = Math.max(last, entry.archetype?.seq ?? 0, entry.cover?.seq ?? 0)
  }
  return last
}

/**
 * The overrides after a person picks on `card`: each field the change sets is saved, as the latest
 * decision, under every member the card has now. Clearing a field is saved the same way, so an older pick
 * a member kept while it was in another lane does not come back.
 */
export function withLaneHeadPick(
  overrides: LaneHeadOverrideMap,
  card: WorkflowLaneCard,
  change: LaneHeadPickChange,
): LaneHeadOverrideMap {
  const seq = lastPickSeq(overrides) + 1
  const out: Record<string, LaneHeadOverride> = { ...overrides }
  for (const key of laneMemberKeys(card)) {
    out[key] = {
      ...out[key],
      ...(change.archetype !== undefined ? { archetype: { value: change.archetype, seq } } : {}),
      ...(change.cover !== undefined ? { cover: { value: change.cover, seq } } : {}),
    }
  }
  return out
}

function isPlainRecord(raw: unknown): raw is Record<string, unknown> {
  return typeof raw === 'object' && raw !== null && !Array.isArray(raw)
}

/** A stored decision, when its order is a whole number above zero and its value parses; null clears. */
function decodeDecision<T>(raw: unknown, parse: (value: string) => T | null): LaneHeadDecision<T> | undefined {
  if (!isPlainRecord(raw)) return undefined
  const seq = raw.seq
  if (typeof seq !== 'number' || !Number.isSafeInteger(seq) || seq < 1) return undefined
  if (raw.value === null) return { value: null, seq }
  if (typeof raw.value !== 'string') return undefined
  const value = parse(raw.value)
  return value === null ? undefined : { value, seq }
}

function decodeOverrideEntry(raw: unknown): LaneHeadOverride | null {
  if (!isPlainRecord(raw)) return null
  const archetype = decodeDecision(raw.archetype, parseLaneArchetype)
  const cover = decodeDecision(raw.cover, normalizeLaneCover)
  if (archetype === undefined && cover === undefined) return null
  return {
    ...(archetype !== undefined ? { archetype } : {}),
    ...(cover !== undefined ? { cover } : {}),
  }
}

function readAllWorkspaceOverrides(): Record<string, Record<string, LaneHeadOverride>> {
  if (typeof window === 'undefined') return {}
  try {
    const raw = window.localStorage?.getItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    if (!raw) return {}
    const parsed: unknown = JSON.parse(raw)
    if (!isPlainRecord(parsed) || parsed.v !== LANE_HEAD_PICKS_LAYOUT || !isPlainRecord(parsed.workspaces)) {
      return {}
    }
    const result: Record<string, Record<string, LaneHeadOverride>> = {}
    for (const [wsId, wsVal] of Object.entries(parsed.workspaces)) {
      if (!isPlainRecord(wsVal)) continue
      const map: Record<string, LaneHeadOverride> = {}
      for (const [key, entryVal] of Object.entries(wsVal)) {
        const decoded = decodeOverrideEntry(entryVal)
        if (decoded !== null) map[key] = decoded
      }
      if (Object.keys(map).length > 0) result[wsId] = map
    }
    return result
  } catch {
    return {}
  }
}

export function loadLaneHeadOverrides(workspaceId: string): LaneHeadOverrideMap {
  const wsKey = workspaceId.trim() || 'default'
  const all = readAllWorkspaceOverrides()
  return all[wsKey] ?? {}
}

export function saveLaneHeadOverrides(workspaceId: string, overrides: LaneHeadOverrideMap): void {
  if (typeof window === 'undefined') return
  const wsKey = workspaceId.trim() || 'default'
  try {
    const all = readAllWorkspaceOverrides()
    const clean: Record<string, LaneHeadOverride> = {}
    for (const [key, entry] of Object.entries(overrides)) {
      const decoded = decodeOverrideEntry(entry)
      if (decoded !== null) clean[key] = decoded
    }
    if (Object.keys(clean).length === 0) {
      delete all[wsKey]
    } else {
      all[wsKey] = clean
    }
    if (Object.keys(all).length === 0) {
      window.localStorage?.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    } else {
      window.localStorage?.setItem(
        LANE_HEAD_OVERRIDES_STORAGE_KEY,
        JSON.stringify({ v: LANE_HEAD_PICKS_LAYOUT, workspaces: all }),
      )
    }
  } catch {
    // Ignore storage quota or private-mode access errors.
  }
}

export interface ResolvedLaneIdentity {
  /** The kind picked for this card on this device; null when nobody picked one. */
  readonly archetype: LaneArchetype | null
  /** The cover picked for this card on this device; null shows the automatic head. */
  readonly cover: string | null
  readonly autoTheme: BuiltInCoverSlug
  readonly topic: LaneTopicDomain
  readonly tier: LaneScaleTier
  readonly hasOverride: boolean
}

export function resolveWorkflowLaneIdentity(
  card: WorkflowLaneCard,
  opts: {
    readonly overrides?: LaneHeadOverrideMap
    readonly focusedLaneId?: string | null
  } = {},
): ResolvedLaneIdentity {
  const { archetype, cover } = laneHeadPickOf(opts.overrides ?? {}, card)
  const hasOverride = archetype !== null || cover !== null

  return {
    archetype,
    cover,
    autoTheme: detectWorkflowLaneCoverTheme(card, archetype),
    topic: detectWorkflowLaneTopic(card),
    tier: classifyWorkflowLaneScaleTier(card, opts.focusedLaneId ?? null),
    hasOverride,
  }
}

/* ── Deterministic Sibling Auto-Head De-Duplication ─────────────────── */

export type AutoLaneHeadMode = 'pinned' | 'curated' | 'poster'

export interface AutoLaneHeadAssignment {
  readonly autoMode: AutoLaneHeadMode
  /** Effective cover passed into `LaneHeadTile` (`null` renders tactile Bauhaus poster). */
  readonly displayCover: string | null
  readonly theme: BuiltInCoverSlug
  readonly posterSeed: string
}

/**
 * Assigns zero-config representative artwork across visible lanes without duplicating
 * curated `.webp` covers on sibling lanes:
 * - Explicitly pinned lanes (a cover picked on this device) keep their cover
 *   and reserve any built-in `.webp` slug they use.
 * - The first auto lane claiming a theme receives the curated `.webp` cover (`curated`).
 * - Any subsequent auto lane sharing that theme automatically receives a unique
 *   seed-generated tactile Bauhaus isometric poster (`poster`).
 */
export function assignAutoLaneHeads(
  entries: readonly { readonly card: WorkflowLaneCard; readonly identity: ResolvedLaneIdentity }[],
): ReadonlyMap<string, AutoLaneHeadAssignment> {
  const claimedCurated = new Set<BuiltInCoverSlug>()
  for (const { identity } of entries) {
    if (identity.cover !== null && isBuiltInCoverSlug(identity.cover)) {
      claimedCurated.add(identity.cover)
    }
  }

  const out = new Map<string, AutoLaneHeadAssignment>()
  const usedPosterSeeds = new Set<string>()
  for (const { card, identity } of entries) {
    const baseSeed = `${card.id}::${card.title}`
    if (identity.cover !== null) {
      const theme = isBuiltInCoverSlug(identity.cover) ? identity.cover : identity.autoTheme
      const isPoster = isPosterCoverSlug(identity.cover)
      out.set(card.id, {
        autoMode: 'pinned',
        displayCover: isPoster ? null : identity.cover,
        theme,
        posterSeed: isPoster ? `${identity.cover}::${card.id}` : baseSeed,
      })
      continue
    }

    if (!claimedCurated.has(identity.autoTheme)) {
      claimedCurated.add(identity.autoTheme)
      out.set(card.id, {
        autoMode: 'curated',
        displayCover: identity.autoTheme,
        theme: identity.autoTheme,
        posterSeed: baseSeed,
      })
    } else {
      let posterSeed = baseSeed
      let salt = 1
      while (usedPosterSeeds.has(posterSeed)) {
        posterSeed = `${baseSeed}::${salt}`
        salt += 1
      }
      usedPosterSeeds.add(posterSeed)
      out.set(card.id, {
        autoMode: 'poster',
        displayCover: null,
        theme: identity.autoTheme,
        posterSeed,
      })
    }
  }
  return out
}

export interface ResolvedPatchIdentity {
  /** The kind the patch TOML holds; null when it holds none. */
  readonly archetype: LaneArchetype | null
  readonly cover: string | null
  readonly autoTheme: BuiltInCoverSlug
  readonly topic: LaneTopicDomain
  readonly tier: LaneScaleTier
  readonly hasOverride: boolean
}

export function resolvePatchIdentity(
  patch: PatchbayPatch,
  groups: readonly PatchbayGroup[],
): ResolvedPatchIdentity {
  const archetype = parseLaneArchetype(patch.archetype ?? null)
  const cover = normalizeLaneCover(patch.cover ?? null)
  return {
    archetype,
    cover,
    autoTheme: detectPatchCoverTheme(patch, groups, archetype),
    topic: detectPatchTopic(patch, groups),
    tier: classifyPatchScaleTier(patch, groups, archetype),
    hasOverride: archetype !== null || cover !== null,
  }
}
