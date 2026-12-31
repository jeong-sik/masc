/**
 * Live Entity Sources, Prefix Scopes, Grouping & Lazy Background Fill for `⌘K`.
 *
 * Zero-fetch contract on empty open (`shell.test.ts:755-795`):
 * - Opening `⌘K` with `query === ''` reads ONLY already-warm caches and Relay store
 *   synchronously (`0` network requests).
 * - Lazy background fill runs with `AbortController` + `isEpochCurrent(startEpoch)`
 *   ONLY when the user enters a prefix (`@`, `#`, `!`), types a non-empty search
 *   query (40ms debounce), or clicks a live-entity scope chip (`0ms`).
 */

import { useEffect, useMemo, useRef, useState } from 'react'
import { createOperationDescriptor, getFragment, getRequest, getSingularSelector } from 'relay-runtime'
import WikiPageListFragment, { type WikiPageList_query$data } from '../__generated__/WikiPageList_query.graphql'
import type { WikiTabIndexQuery } from '../__generated__/WikiTabIndexQuery.graphql'
import {
  createCommandSearcher,
  type CommandSearcher,
  type CommandSearchMatch,
} from '../components/primitives/command-search'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../core/auth'
import { keeperRosterSources } from '../core/observer'
import { fetchRelayQuery, getRelayEnvironment } from '../core/relay-environment'
import { resourceCache } from '../core/resource-cache'
import { resolveCopy, type BilingualCopy } from '../lib/copy'
import type { CodeRead } from '../lib/wire-decode'
import { entityPath, keeperPath, ROUTE } from '../routes/paths'
import { isRouteLockedForSession, navigate } from '../routes/router'
import { SANDBOXES_KEY, loadSandboxFleet } from '../workspaces/infra/sandbox-fleet-read'
import type { SandboxFleet, SandboxFleetRead } from '../workspaces/infra/sandboxes-model'
import {
  canAccessKeeperChat,
  canAccessKeeperPrivateContent,
  canAdminOperatorKeeper,
} from '../workspaces/keepers/keeper-access'
import { NOT_STARTED_LABEL, keeperPhaseLabel, parseKeeperPhase } from '../workspaces/keepers/keeper-health'
import { pauseKeeperAction, resumeKeeperAction } from '../workspaces/keepers/keeper-lifecycle-api'
import { actionNotice, failedAction, type KeeperActionNotice } from '../workspaces/keepers/keeper-lifecycle-feedback'
import { loadKeeperRoster, type KeeperListing } from '../workspaces/keepers/keeper-roster-read'
import type { KeeperRosterItem } from '../workspaces/keepers/types'
import {
  PUBLISHED_ARTIFACTS_LIST_KEY,
  readPublishedArtifactsList,
  type ArtifactListBundle,
} from '../workspaces/knowledge/artifact-observations'
import {
  DEFAULT_WIKI_PAGE_FILTERS,
  wikiPageQueryVariables,
  wikiTabIndexQuery,
  type WikiPageListNode,
} from '../workspaces/knowledge/wiki-page-list'
import type { PublishedArtifactItem } from '../workspaces/knowledge/types'
import {
  executionKey,
  loadTaskSources,
  planningKey,
  type ExecutionTasks,
  type PlanningTasks,
} from '../workspaces/work/task-sources'
import type { GoalItem, TaskItem } from '../workspaces/work/types'
import type { PaletteCommand } from './command-palette'
import type { BoardFeedPost } from './notifications/diff'
import { readBoardFeed } from './notifications/feed'
import { pushShellToast, type ShellToastTone } from './shell-state'

export type PaletteScope = 'all' | 'keepers' | 'tasks' | 'goals' | 'knowledge' | 'files' | 'memos' | 'sandboxes' | 'commands'
export type PalettePrefixChar = '@' | '#' | '!' | '>' | ':file' | '~memo'

export interface ParsedPaletteQuery {
  readonly scope: PaletteScope
  readonly term: string
  readonly hasPrefix: boolean
  readonly prefix: PalettePrefixChar | null
}

export type PaletteSectionId =
  | 'recent'
  | 'keepers'
  | 'goals_tasks'
  | 'knowledge'
  | 'files'
  | 'memos'
  | 'sandboxes'
  | 'routes'
  | 'settings'
  | 'actions'

export interface PaletteScopeChip {
  readonly scope: PaletteScope
  readonly label: BilingualCopy
  readonly prefix?: PalettePrefixChar
  readonly memberOnly?: boolean
  readonly adminOnly?: boolean
}

export interface PaletteSectionGroup {
  readonly id: PaletteSectionId
  readonly label: string
  readonly matches: readonly CommandSearchMatch<PaletteCommand>[]
  /** Total available items in this section before display capping (when truncated). */
  readonly totalCount?: number
}

export type LiveEntityBucket =
  | 'keepers'
  | 'tasks'
  | 'goals'
  | 'board'
  | 'artifacts'
  | 'wiki'
  | 'sandboxes'

export interface LiveEntityFailure {
  readonly bucket: LiveEntityBucket
  readonly label: string
  readonly message: string
}

const BUCKET_LABELS: Readonly<Record<LiveEntityBucket, string>> = {
  keepers: 'Keepers',
  tasks: 'Tasks',
  goals: 'Goals',
  board: 'Board',
  artifacts: 'Artifacts',
  wiki: 'Wiki',
  sandboxes: '샌드박스',
}

function bucketMatchesScope(bucket: LiveEntityBucket, scope: PaletteScope): boolean {
  switch (scope) {
    case 'all':
      return true
    case 'keepers':
      return bucket === 'keepers'
    case 'tasks':
      return bucket === 'tasks'
    case 'goals':
      return bucket === 'goals'
    case 'knowledge':
      return bucket === 'board' || bucket === 'artifacts' || bucket === 'wiki'
    case 'files':
    case 'memos':
      return false
    case 'sandboxes':
      return bucket === 'sandboxes'
    case 'commands':
      return false
  }
}

export interface LiveEntitySnapshot {
  readonly keepers: readonly KeeperRosterItem[]
  readonly tasks: readonly TaskItem[]
  readonly goals: readonly Pick<GoalItem, 'id' | 'title' | 'phase'>[]
  readonly boardPosts: readonly BoardFeedPost[]
  readonly artifacts: readonly PublishedArtifactItem[]
  readonly wikiPages: readonly WikiPageListNode[]
  readonly sandboxFleet: SandboxFleet | null
}

interface BoardFeedCache {
  readonly posts: readonly BoardFeedPost[]
}

const BOARD_FEED_CACHE_KEY = 'shell:notifications:board'
export const UNPREFIXED_FILL_DEBOUNCE_MS = 40
const HANGUL_RE = /[\u1100-\u11FF\u3130-\u318F\uAC00-\uD7AF]/

export interface PreIndexedPaletteCommand {
  readonly item: PaletteCommand
  readonly titleLower: string
  readonly subLower: string
  readonly categoryLower: string
  readonly keywordsLower: string
  readonly haystackLower: string
}

export interface PaletteSearchResult {
  readonly matches: readonly CommandSearchMatch<PaletteCommand>[]
  readonly totalMatched: number
}

export interface PaletteSearchIndex {
  readonly size: number
  search(query: string, limit?: number): PaletteSearchResult
}

function findPreLoweredRanges(
  textLower: string,
  tokens: readonly string[],
): [number, number][] {
  const ranges: [number, number][] = []
  for (let i = 0; i < tokens.length; i += 1) {
    const tok = tokens[i]!
    if (!tok) continue
    const idx = textLower.indexOf(tok)
    if (idx !== -1) {
      ranges.push([idx, idx + tok.length])
    }
  }
  if (ranges.length > 1) {
    ranges.sort((a, b) => a[0] - b[0])
  }
  return ranges
}

function isWordBoundaryMatch(textLower: string, token: string): boolean {
  const idx = textLower.indexOf(token)
  if (idx <= 0) return idx === 0
  const prev = textLower.charCodeAt(idx - 1)
  return prev === 32 || prev === 45 || prev === 95 || prev === 47 || prev === 46 || prev === 183
}

/**
 * Pure: pre-normalize lowercase search fields ONCE per catalog snapshot so every
 * keystroke avoids `.toLowerCase()` allocations and haystack string concatenation.
 * Falls back lazily to `@leeoniya/ufuzzy` ONLY for Latin fuzzy queries that do not
 * fill `limit` via exact/substring tokens.
 */
export function createPaletteSearchIndex(
  items: readonly PaletteCommand[],
): PaletteSearchIndex {
  const entries: PreIndexedPaletteCommand[] = new Array(items.length)
  for (let i = 0; i < items.length; i += 1) {
    const item = items[i]!
    const titleLower = item.label.toLowerCase()
    const subLower = item.subtitle ? item.subtitle.toLowerCase() : ''
    const categoryLower = item.category ? item.category.toLowerCase() : ''
    const keywordsLower = item.keywords && item.keywords.length > 0
      ? item.keywords.join(' ').toLowerCase()
      : ''
    let haystackLower = titleLower
    if (categoryLower) haystackLower += ` ${categoryLower}`
    if (subLower) haystackLower += ` ${subLower}`
    if (keywordsLower) haystackLower += ` ${keywordsLower}`
    entries[i] = {
      item,
      titleLower,
      subLower,
      categoryLower,
      keywordsLower,
      haystackLower,
    }
  }

  let lazyFuzzy: CommandSearcher<PaletteCommand> | null = null
  const getFuzzy = () => {
    if (lazyFuzzy === null) {
      lazyFuzzy = createCommandSearcher(items)
    }
    return lazyFuzzy
  }

  return {
    size: entries.length,
    search(query: string, limit = 40): PaletteSearchResult {
      const trimmed = query.trim()
      if (trimmed === '') {
        const sliceLen = Math.min(items.length, limit)
        const matches: CommandSearchMatch<PaletteCommand>[] = new Array(sliceLen)
        for (let i = 0; i < sliceLen; i += 1) {
          matches[i] = { item: items[i]!, labelRanges: [], score: i }
        }
        return { matches, totalMatched: items.length }
      }

      const queryLower = trimmed.toLowerCase()
      const tokens = queryLower.split(/\s+/).filter(Boolean)
      const firstToken = tokens[0]!
      const multiToken = tokens.length > 1

      const scored: { readonly entry: PreIndexedPaletteCommand; readonly rank: number; readonly index: number }[] = []
      for (let i = 0; i < entries.length; i += 1) {
        const entry = entries[i]!
        const hay = entry.haystackLower
        if (!hay.includes(firstToken)) continue
        if (multiToken) {
          let allMatch = true
          for (let t = 1; t < tokens.length; t += 1) {
            if (!hay.includes(tokens[t]!)) {
              allMatch = false
              break
            }
          }
          if (!allMatch) continue
        }

        let rank: number
        if (entry.titleLower === queryLower) {
          rank = 0
        } else if (entry.titleLower.startsWith(queryLower)) {
          rank = 1
        } else if (isWordBoundaryMatch(entry.titleLower, firstToken)) {
          rank = 2
        } else if (entry.titleLower.includes(firstToken)) {
          rank = 3
        } else if (entry.keywordsLower.includes(firstToken) || entry.categoryLower.includes(firstToken)) {
          rank = 4
        } else {
          rank = 5
        }
        scored.push({ entry, rank, index: i })
      }

      if (scored.length > 1) {
        scored.sort((a, b) => {
          if (a.rank !== b.rank) return a.rank - b.rank
          const lenDiff = a.entry.titleLower.length - b.entry.titleLower.length
          if (lenDiff !== 0) return lenDiff
          return a.index - b.index
        })
      }

      const out: CommandSearchMatch<PaletteCommand>[] = []
      const take = Math.min(scored.length, limit)
      for (let i = 0; i < take; i += 1) {
        const hit = scored[i]!
        out.push({
          item: hit.entry.item,
          labelRanges: findPreLoweredRanges(hit.entry.titleLower, tokens),
          score: i,
        })
      }
      let totalMatched = scored.length

      // Lazy uFuzzy fallback for non-Hangul fuzzy / acronym / typo queries.
      if (!HANGUL_RE.test(trimmed) && out.length < limit) {
        const fuzzyHits = getFuzzy().search(trimmed, limit)
        if (fuzzyHits.length > 0) {
          const seen = new Set(out.map((m) => m.item.id))
          for (const hit of fuzzyHits) {
            if (seen.has(hit.item.id)) continue
            seen.add(hit.item.id)
            totalMatched += 1
            if (out.length < limit) {
              out.push({
                item: hit.item,
                labelRanges: hit.labelRanges,
                score: out.length,
              })
            }
          }
        }
      }

      return { matches: out, totalMatched }
    },
  }
}

export const PALETTE_SCOPE_CHIPS: readonly PaletteScopeChip[] = [
  { scope: 'all', label: { ko: '전체', en: 'All' } },
  { scope: 'keepers', label: { ko: '@ Keeper', en: '@ Keepers' }, prefix: '@', memberOnly: true },
  { scope: 'tasks', label: { ko: '# Task', en: '# Tasks' }, prefix: '#', memberOnly: true },
  { scope: 'goals', label: { ko: '! Goal', en: '! Goals' }, prefix: '!', memberOnly: true },
  { scope: 'knowledge', label: { ko: 'Board·Wiki', en: 'Board · Wiki' }, memberOnly: true },
  { scope: 'files', label: { ko: ':file 파일', en: ':file Files' }, prefix: ':file', memberOnly: true },
  { scope: 'memos', label: { ko: '~memo 메모', en: '~memo Memos' }, prefix: '~memo', memberOnly: true },
  { scope: 'sandboxes', label: { ko: 'Sandbox', en: 'Sandboxes' }, adminOnly: true },
  { scope: 'commands', label: { ko: '> 명령', en: '> Commands' }, prefix: '>' },
]

export const PALETTE_SECTION_ORDER: readonly PaletteSectionId[] = [
  'recent',
  'keepers',
  'goals_tasks',
  'knowledge',
  'files',
  'memos',
  'sandboxes',
  'routes',
  'settings',
  'actions',
]

const PALETTE_SECTION_COPY: Readonly<Record<PaletteSectionId, BilingualCopy>> = {
  recent: { ko: '최근 사용', en: 'Recent' },
  keepers: { ko: 'Keepers', en: 'Keepers' },
  goals_tasks: { ko: 'Goal · Task', en: 'Goals & Tasks' },
  knowledge: { ko: 'Board · Wiki · Artifacts', en: 'Board · Wiki · Artifacts' },
  files: { ko: '파일', en: 'Files' },
  memos: { ko: '메모', en: 'Memos' },
  sandboxes: { ko: '샌드박스', en: 'Sandboxes' },
  routes: { ko: '화면 · 메뉴', en: 'Screens & Menus' },
  settings: { ko: '설정', en: 'Settings' },
  actions: { ko: '실행', en: 'Actions' },
}

export function paletteSectionLabel(section: PaletteSectionId): string {
  return resolveCopy(PALETTE_SECTION_COPY[section])
}

/** Pure: parse a leading `@`, `#`, `!`, `>`, `:file`, or `~memo` scope prefix from raw palette input. */
export function parsePaletteQuery(raw: string): ParsedPaletteQuery {
  const trimmed = raw.trimStart()
  const fileMatch = /^:file(?:\s+(.*))?$/i.exec(trimmed)
  if (fileMatch) {
    return {
      scope: 'files',
      term: (fileMatch[1] ?? '').trim(),
      hasPrefix: true,
      prefix: ':file',
    }
  }
  const memoMatch = /^~memo(?:\s+(.*))?$/i.exec(trimmed)
  if (memoMatch) {
    return {
      scope: 'memos',
      term: (memoMatch[1] ?? '').trim(),
      hasPrefix: true,
      prefix: '~memo',
    }
  }
  const lead = trimmed[0]
  if (lead === '@' || lead === '#' || lead === '!' || lead === '>') {
    const scope: PaletteScope =
      lead === '@' ? 'keepers'
        : lead === '#' ? 'tasks'
          : lead === '!' ? 'goals'
            : 'commands'
    return {
      scope,
      term: trimmed.slice(1).trim(),
      hasPrefix: true,
      prefix: lead,
    }
  }
  return {
    scope: 'all',
    term: raw.trim(),
    hasPrefix: false,
    prefix: null,
  }
}

export function sectionOfPaletteCommand(cmd: PaletteCommand): PaletteSectionId {
  switch (cmd.group) {
    case 'Keeper':
      return 'keepers'
    case 'Task':
    case 'Goal':
      return 'goals_tasks'
    case 'Board':
    case 'Wiki':
    case 'Artifact':
      return 'knowledge'
    case 'File':
      return 'files'
    case 'Memo':
      return 'memos'
    case 'Sandbox':
      return 'sandboxes'
    case 'Route':
    case 'Account':
      return 'routes'
    case 'Setting':
    case 'Theme':
      return 'settings'
    case 'Action':
      return 'actions'
  }
}

export function matchesPaletteScope(cmd: PaletteCommand, scope: PaletteScope): boolean {
  switch (scope) {
    case 'all':
      return true
    case 'keepers':
      return cmd.group === 'Keeper'
    case 'tasks':
      return cmd.group === 'Task'
    case 'goals':
      return cmd.group === 'Goal'
    case 'knowledge':
      return cmd.group === 'Board' || cmd.group === 'Wiki' || cmd.group === 'Artifact'
    case 'files':
      return cmd.group === 'File'
    case 'memos':
      return cmd.group === 'Memo'
    case 'sandboxes':
      return cmd.group === 'Sandbox'
    case 'commands':
      return cmd.group === 'Route'
        || cmd.group === 'Account'
        || cmd.group === 'Setting'
        || cmd.group === 'Theme'
        || cmd.group === 'Action'
  }
}

/** Pure: group search matches under canonical section headers. When searching with a non-empty
 *  term, sections are ordered by their top-ranked match so index 0 stays the best overall hit. */
export function groupPaletteMatches(
  matches: readonly CommandSearchMatch<PaletteCommand>[],
  opts: {
    readonly recentMatches?: readonly CommandSearchMatch<PaletteCommand>[]
    readonly orderByBestScore?: boolean
    readonly sectionTotals?: Readonly<Partial<Record<PaletteSectionId, number>>>
  } = {},
): readonly PaletteSectionGroup[] {
  const sections: PaletteSectionGroup[] = []
  const recent = opts.recentMatches ?? []
  if (recent.length > 0) {
    sections.push({
      id: 'recent',
      label: paletteSectionLabel('recent'),
      matches: recent,
    })
  }

  const buckets = new Map<PaletteSectionId, CommandSearchMatch<PaletteCommand>[]>()
  for (const match of matches) {
    const id = sectionOfPaletteCommand(match.item)
    const bucket = buckets.get(id)
    if (bucket) bucket.push(match)
    else buckets.set(id, [match])
  }

  const canonicalIndex = new Map(PALETTE_SECTION_ORDER.map((id, i) => [id, i]))
  const populated = [...buckets.entries()].map(([id, items]) => ({
    id,
    label: paletteSectionLabel(id),
    matches: items,
    totalCount: opts.sectionTotals?.[id],
    bestScore: items[0]?.score ?? Number.MAX_SAFE_INTEGER,
    order: canonicalIndex.get(id) ?? Number.MAX_SAFE_INTEGER,
  }))

  populated.sort((a, b) => {
    if (opts.orderByBestScore && a.bestScore !== b.bestScore) return a.bestScore - b.bestScore
    return a.order - b.order
  })

  for (const group of populated) {
    sections.push({
      id: group.id,
      label: group.label,
      matches: group.matches,
      ...(group.totalCount !== undefined ? { totalCount: group.totalCount } : {}),
    })
  }
  return sections
}

function toShellToastTone(tone: KeeperActionNotice['tone']): ShellToastTone {
  switch (tone) {
    case 'success': return 'success'
    case 'info': return 'info'
    case 'warn': return 'warning'
    case 'bad': return 'error'
  }
}

/** Mirror `keeperLaneButton` (`keeper-header.ts:195-210`) for pause/resume eligibility. */
export function keeperPaletteLifecycleAction(
  keeper: Pick<KeeperRosterItem, 'phase' | 'paused' | 'keepalive_running' | 'declaration'>,
): 'pause' | 'resume' | null {
  if (keeper.declaration) return null
  switch (parseKeeperPhase(keeper.phase)) {
    case 'running':
      return keeper.paused ? 'resume' : 'pause'
    case 'draining':
    case 'restarting':
      return keeper.paused ? null : 'pause'
    case 'paused':
      return 'resume'
    case 'offline':
    case 'stopped':
    case 'crashed':
      return keeper.paused ? 'resume' : null
    case null:
      if (keeper.paused) return 'resume'
      return keeper.keepalive_running ? 'pause' : null
  }
}

function codeReadText<K extends string>(code: CodeRead<K>): string {
  switch (code.kind) {
    case 'known': return code.code
    case 'unknown': return code.raw
    case 'absent': return '알 수 없음'
  }
}

function keeperSubtitle(keeper: KeeperRosterItem): string {
  const phase = keeper.declaration ? NOT_STARTED_LABEL : keeperPhaseLabel(keeper.phase)
  const parts = ['대화 열기', phase]
  if (keeper.paused && parseKeeperPhase(keeper.phase) !== 'paused') parts.push('일시정지')
  if (keeper.runtime_id) parts.push(keeper.runtime_id)
  return parts.join(' · ')
}

export interface LiveEntityCommandSet {
  /** Primary entity rows + Keeper instant actions (full searchable catalog). */
  readonly all: readonly PaletteCommand[]
  /** Compact primary rows only (shown on empty unprefixed open so Keepers do not repeat 4x). */
  readonly primary: readonly PaletteCommand[]
}

const EMPTY_ENTITY_COMMAND_SET: LiveEntityCommandSet = { all: [], primary: [] }

function buildKeeperEntityCommands(
  session: AuthSession,
  keepers: readonly KeeperRosterItem[],
): LiveEntityCommandSet {
  if (keepers.length === 0) return EMPTY_ENTITY_COMMAND_SET
  const all: PaletteCommand[] = []
  const primary: PaletteCommand[] = []
  for (const k of keepers) {
    const canChat = canAccessKeeperChat(k.ownership, session)
    const canPrivate = canAccessKeeperPrivateContent(k.ownership, session)
    const canLifecycle = canAdminOperatorKeeper(k.ownership, session)
    const chatDest = keeperPath(k.name, 'chat')
    const primaryCmd: PaletteCommand = {
      id: `keeper:${k.name}`,
      label: k.name,
      category: 'Keeper',
      group: 'Keeper',
      subtitle: keeperSubtitle(k),
      keywords: [
        '@', 'keeper', '키퍼', '대화 열기', 'chat', k.name, k.phase, k.health,
        ...(k.runtime_id ? [k.runtime_id] : []),
      ],
      destination: chatDest,
      locked: !canChat,
      run: () => navigate(chatDest),
    }
    all.push(primaryCmd)
    primary.push(primaryCmd)

    if (canChat) {
      if (canPrivate) {
        const filesDest = keeperPath(k.name, 'files')
        all.push({
          id: `keeper-action:${k.name}:files`,
          label: `${k.name} · 파일 열기`,
          category: 'Keeper',
          group: 'Keeper',
          subtitle: 'Keeper 파일 탐색기',
          keywords: ['@', 'keeper', '키퍼', 'files', '파일', '파일 열기', '코드', k.name],
          destination: filesDest,
          locked: false,
          run: () => navigate(filesDest),
        })
      }

      if (!k.declaration) {
        const debugDest = `${chatDest}?panel=debug`
        all.push({
          id: `keeper-action:${k.name}:debug`,
          label: `${k.name} · 디버그 · 실행 추적`,
          category: 'Keeper',
          group: 'Keeper',
          subtitle: 'Debug Companion 열기',
          keywords: ['@', 'keeper', '키퍼', 'debug', 'trace', '디버그', '실행 추적', k.name],
          destination: debugDest,
          locked: false,
          run: () => navigate(debugDest),
        })
      }

      const lifecycle = canLifecycle ? keeperPaletteLifecycleAction(k) : null
      if (lifecycle !== null) {
        const isPause = lifecycle === 'pause'
        all.push({
          id: `keeper-action:${k.name}:${lifecycle}`,
          label: isPause ? `${k.name} · 일시정지` : `${k.name} · 재개`,
          category: 'Keeper',
          group: 'Keeper',
          subtitle: isPause ? 'Keeper 실행 일시정지' : 'Keeper 실행 재개',
          keywords: [
            '@', 'keeper', '키퍼', k.name,
            ...(isPause ? ['pause', '일시정지', '멈춤'] : ['resume', '재개', '다시 시작']),
          ],
          locked: false,
          run: async () => {
            const cur = authSession.peek()
            if (!canAdminOperatorKeeper(k.ownership, cur)) return
            const startEpoch = currentSessionEpoch()
            const actionLabel = isPause ? `${k.name} 일시정지` : `${k.name} 재개`
            const res = isPause ? await pauseKeeperAction(k.name) : await resumeKeeperAction(k.name)
            if (!isEpochCurrent(startEpoch)) return
            const notice = res.ok ? actionNotice(actionLabel, res.value) : failedAction(actionLabel, res.error)
            pushShellToast(notice.text, toShellToastTone(notice.tone))
            void loadKeeperRoster('manual')
          },
        })
      }
    }
  }
  return { all, primary }
}

function buildGoalEntityCommands(
  goals: readonly Pick<GoalItem, 'id' | 'title' | 'phase'>[],
  memberLocked: boolean,
): readonly PaletteCommand[] {
  if (goals.length === 0) return []
  const out: PaletteCommand[] = new Array(goals.length)
  for (let i = 0; i < goals.length; i += 1) {
    const g = goals[i]!
    const dest = entityPath(ROUTE.workGoals, g.id)
    out[i] = {
      id: `goal:${g.id}`,
      label: g.title || g.id,
      category: 'Goal',
      group: 'Goal',
      subtitle: `${g.id} · ${g.phase}`,
      keywords: ['!', 'goal', '목표', g.id, g.title, g.phase],
      destination: dest,
      locked: memberLocked,
      run: () => navigate(dest),
    }
  }
  return out
}

function buildTaskEntityCommands(
  tasks: readonly TaskItem[],
  memberLocked: boolean,
): readonly PaletteCommand[] {
  if (tasks.length === 0) return []
  const out: PaletteCommand[] = new Array(tasks.length)
  for (let i = 0; i < tasks.length; i += 1) {
    const t = tasks[i]!
    const dest = entityPath(ROUTE.workTasks, t.id)
    const subtitleParts = [t.id, t.status]
    if (t.assignee) subtitleParts.push(`@${t.assignee}`)
    out[i] = {
      id: `task:${t.id}`,
      label: t.title || t.id,
      category: 'Task',
      group: 'Task',
      subtitle: subtitleParts.join(' · '),
      keywords: [
        '#', 'task', '태스크', '작업', t.id, t.title, t.status,
        ...(t.assignee ? [t.assignee] : []),
        ...(t.goalId ? [t.goalId] : []),
      ],
      destination: dest,
      locked: memberLocked,
      run: () => navigate(dest),
    }
  }
  return out
}

function buildBoardEntityCommands(
  posts: readonly BoardFeedPost[],
  memberLocked: boolean,
): readonly PaletteCommand[] {
  if (posts.length === 0) return []
  const out: PaletteCommand[] = new Array(posts.length)
  for (let i = 0; i < posts.length; i += 1) {
    const p = posts[i]!
    const dest = entityPath(ROUTE.knowledgeBoard, p.postId)
    out[i] = {
      id: `board:${p.postId}`,
      label: p.title || p.postId,
      category: 'Board',
      group: 'Board',
      subtitle: p.replyCount > 0 ? `${p.author} · 댓글 ${p.replyCount}` : p.author,
      keywords: ['board', '보드', '게시글', p.postId, p.title, p.author],
      destination: dest,
      locked: memberLocked,
      run: () => navigate(dest),
    }
  }
  return out
}

function buildWikiEntityCommands(
  pages: readonly WikiPageListNode[],
  memberLocked: boolean,
): readonly PaletteCommand[] {
  if (pages.length === 0) return []
  const out: PaletteCommand[] = new Array(pages.length)
  for (let i = 0; i < pages.length; i += 1) {
    const w = pages[i]!
    const dest = entityPath(ROUTE.knowledgeWiki, w.slug)
    out[i] = {
      id: `wiki:${w.slug}`,
      label: w.title || w.slug,
      category: 'Wiki',
      group: 'Wiki',
      subtitle: w.tags.length > 0 ? `${w.slug} · ${w.tags.slice(0, 3).join(', ')}` : w.slug,
      keywords: ['wiki', '위키', w.slug, w.title, ...w.tags, ...(w.summary ? [w.summary] : [])],
      destination: dest,
      locked: memberLocked,
      run: () => navigate(dest),
    }
  }
  return out
}

function buildArtifactEntityCommands(
  artifacts: readonly PublishedArtifactItem[],
  memberLocked: boolean,
): readonly PaletteCommand[] {
  if (artifacts.length === 0) return []
  const out: PaletteCommand[] = new Array(artifacts.length)
  for (let i = 0; i < artifacts.length; i += 1) {
    const a = artifacts[i]!
    const dest = entityPath(ROUTE.knowledgeArtifacts, a.id)
    out[i] = {
      id: `artifact:${a.id}`,
      label: a.title || a.id,
      category: 'Artifact',
      group: 'Artifact',
      subtitle: `${a.author} · v${a.revision} · ${a.format}`,
      keywords: ['artifact', '아티팩트', '산출물', a.id, a.title, a.author, a.format, ...(a.summary ? [a.summary] : [])],
      destination: dest,
      locked: memberLocked,
      run: () => navigate(dest),
    }
  }
  return out
}

function buildSandboxEntityCommands(
  fleet: SandboxFleet | null,
): readonly PaletteCommand[] {
  if (!fleet) return []
  const out: PaletteCommand[] = []
  const seenIds = new Set<string>()
  const addSandbox = (cmd: PaletteCommand) => {
    if (seenIds.has(cmd.id)) return
    seenIds.add(cmd.id)
    out.push(cmd)
  }

  for (let i = 0; i < fleet.guests.length; i += 1) {
    const g = fleet.guests[i]!
    const key = g.guestName ?? g.keeper ?? `guest-${i}`
    const dest = g.keeper ? keeperPath(g.keeper, 'work-sandbox') : ROUTE.infraSandboxes
    addSandbox({
      id: `sandbox:guest:${key}`,
      label: g.keeper && g.guestName && g.guestName !== g.keeper
        ? `${g.keeper} (${g.guestName})`
        : (g.keeper ?? g.guestName ?? 'microVM'),
      category: '샌드박스',
      group: 'Sandbox',
      subtitle: `${codeReadText(g.backend)} · ${codeReadText(g.presence)}`,
      keywords: [
        'sandbox', '샌드박스', 'microvm',
        ...(g.keeper ? [g.keeper] : []),
        ...(g.guestName ? [g.guestName] : []),
      ],
      destination: dest,
      locked: false,
      run: () => navigate(dest),
    })
  }

  for (let i = 0; i < fleet.pools.length; i += 1) {
    const pool = fleet.pools[i]!
    const name = pool.name ?? pool.host ?? `ssh-pool-${i}`
    const reach = pool.reachability ? ` · ${codeReadText(pool.reachability.status)}` : ''
    addSandbox({
      id: `sandbox:pool:${name}`,
      label: name,
      category: '샌드박스',
      group: 'Sandbox',
      subtitle: `${pool.host ?? 'SSH'}${reach}`,
      keywords: [
        'sandbox', '샌드박스', 'ssh', 'pool', name,
        ...(pool.host ? [pool.host] : []),
        ...(pool.keepers ?? []),
      ],
      destination: ROUTE.infraSandboxes,
      locked: false,
      run: () => navigate(ROUTE.infraSandboxes),
    })
  }

  for (const d of fleet.docker) {
    if (!d.keeper) continue
    const dest = keeperPath(d.keeper, 'work-sandbox')
    addSandbox({
      id: `sandbox:docker:${d.keeper}`,
      label: `${d.keeper} (Docker)`,
      category: '샌드박스',
      group: 'Sandbox',
      subtitle: `Docker · ${codeReadText(d.network)}`,
      keywords: ['sandbox', '샌드박스', 'docker', d.keeper],
      destination: dest,
      locked: false,
      run: () => navigate(dest),
    })
  }

  return out
}

/**
 * Pure: convert a warm live entity snapshot into RBAC-gated `PaletteCommand` items.
 * Performs zero network calls.
 */
export function buildLiveEntityCommands(
  session: AuthSession,
  snapshot: LiveEntitySnapshot,
): LiveEntityCommandSet {
  if (!canAccessMemberWorkspace(session)) {
    return EMPTY_ENTITY_COMMAND_SET
  }

  const memberLocked = isRouteLockedForSession('member', session)
  const keepers = buildKeeperEntityCommands(session, snapshot.keepers)
  const goals = buildGoalEntityCommands(snapshot.goals, memberLocked)
  const tasks = buildTaskEntityCommands(snapshot.tasks, memberLocked)
  const board = buildBoardEntityCommands(snapshot.boardPosts, memberLocked)
  const wiki = buildWikiEntityCommands(snapshot.wikiPages, memberLocked)
  const artifacts = buildArtifactEntityCommands(snapshot.artifacts, memberLocked)
  const sandboxes = canAccessAdmin(session) ? buildSandboxEntityCommands(snapshot.sandboxFleet) : []

  return {
    all: [...keepers.all, ...goals, ...tasks, ...board, ...wiki, ...artifacts, ...sandboxes],
    primary: [...keepers.primary, ...goals, ...tasks, ...board, ...wiki, ...artifacts, ...sandboxes],
  }
}

/** Synchronous, zero-fetch lookup of already-warm Wiki pages in the Relay store. */
export function readWarmWikiPages(): readonly WikiPageListNode[] {
  try {
    const env = getRelayEnvironment()
    const vars = wikiPageQueryVariables(DEFAULT_WIKI_PAGE_FILTERS)
    const operation = createOperationDescriptor(getRequest(wikiTabIndexQuery), vars)
    const root = env.lookup(operation.fragment).data
    if (!root) return []
    const selector = getSingularSelector(getFragment(WikiPageListFragment), root)
    if (!selector) return []
    const data = env.lookup(selector).data as WikiPageList_query$data | null | undefined
    const edges = data?.wikiIndex?.pages?.edges
    if (!Array.isArray(edges)) return []
    const pages: WikiPageListNode[] = []
    for (const edge of edges) {
      const node = edge?.node
      if (node && typeof node.slug === 'string' && node.slug.length > 0 && typeof node.title === 'string') {
        pages.push(node)
      }
    }
    return pages
  } catch {
    return []
  }
}

/**
 * React hook for `CommandPalette`:
 * - Always reads warm caches synchronously (`0` network fetches when `open && effectiveScope === 'all' && term === ''`).
 * - Lazily fills missing entity sources in the background ONLY on explicit prefix,
 *   scope chip selection, or non-empty search query (120ms debounce).
 * - Surfaces real per-bucket read failures honestly and allows retrying failed buckets
 *   (failed buckets are never locked in `filledRef`).
 */
export function useLivePaletteEntities(opts: {
  readonly open: boolean
  readonly session: AuthSession
  readonly effectiveScope: PaletteScope
  readonly term: string
}): {
  readonly entities: LiveEntityCommandSet
  readonly loading: boolean
  readonly failures: readonly LiveEntityFailure[]
  readonly retryFailed: () => void
} {
  const { open, session, effectiveScope, term } = opts
  const epoch = sessionEpoch.value
  const isMember = canAccessMemberWorkspace(session)
  const isAdmin = canAccessAdmin(session)

  // Synchronous warm-cache reads via Preact signals (zero network traffic).
  const rosterObs = resourceCache.observe<KeeperListing>(keeperRosterSources.listing).value
  const execObs = resourceCache.observe<ExecutionTasks>(executionKey).value
  const planObs = resourceCache.observe<PlanningTasks>(planningKey).value
  const boardObs = resourceCache.observe<BoardFeedCache>(BOARD_FEED_CACHE_KEY).value
  const artifactsObs = resourceCache.observe<ArtifactListBundle>(PUBLISHED_ARTIFACTS_LIST_KEY).value
  const sandboxObs = resourceCache.observe<SandboxFleetRead>(SANDBOXES_KEY).value

  const [wikiRev, setWikiRev] = useState(0)
  const [wikiError, setWikiError] = useState<string | null>(null)
  const [thrownErrors, setThrownErrors] = useState<Readonly<Partial<Record<LiveEntityBucket, string>>>>({})
  const [loading, setLoading] = useState(false)
  const sessionAbortRef = useRef<AbortController | null>(null)
  const filledRef = useRef<Set<string>>(new Set())
  const inFlightKeysRef = useRef<Set<string>>(new Set())

  // Open-session lifecycle: abort in-flight workspace snapshots ONLY when the palette
  // closes, sessionEpoch advances, or the component unmounts — never mid-typing.
  useEffect(() => {
    if (!open) {
      sessionAbortRef.current?.abort('palette_closed')
      sessionAbortRef.current = null
      filledRef.current.clear()
      inFlightKeysRef.current.clear()
      setWikiError(null)
      setThrownErrors({})
      setLoading(false)
      return
    }
    const controller = new AbortController()
    sessionAbortRef.current = controller
    return () => {
      controller.abort('palette_session_ended')
      if (sessionAbortRef.current === controller) sessionAbortRef.current = null
      filledRef.current.clear()
      inFlightKeysRef.current.clear()
    }
  }, [open, epoch])

  const wikiPages = useMemo(
    () => (open && isMember ? readWarmWikiPages() : []),
    [open, isMember, epoch, wikiRev],
  )

  const memberLocked = isRouteLockedForSession('member', session)
  const keepersRaw = open && isMember && rosterObs.kind === 'value' ? rosterObs.data.rows : null
  const tasksRaw = open && isMember && execObs.kind === 'value' ? execObs.data.tasks : null
  const goalsRaw = open && isMember && planObs.kind === 'value' ? planObs.data.goals : null
  const boardRaw = open && isMember && boardObs.kind === 'value' ? boardObs.data.posts : null
  const artifactsRaw = open && isMember && artifactsObs.kind === 'value' ? artifactsObs.data.artifacts : null
  const sandboxRaw = open && isAdmin && sandboxObs.kind === 'value' && !('observation' in sandboxObs.data)
    ? sandboxObs.data
    : null

  const keeperCmds = useMemo(
    () => (keepersRaw ? buildKeeperEntityCommands(session, keepersRaw) : EMPTY_ENTITY_COMMAND_SET),
    [session, keepersRaw],
  )
  const goalCmds = useMemo(
    () => (goalsRaw ? buildGoalEntityCommands(goalsRaw, memberLocked) : []),
    [goalsRaw, memberLocked],
  )
  const taskCmds = useMemo(
    () => (tasksRaw ? buildTaskEntityCommands(tasksRaw, memberLocked) : []),
    [tasksRaw, memberLocked],
  )
  const boardCmds = useMemo(
    () => (boardRaw ? buildBoardEntityCommands(boardRaw, memberLocked) : []),
    [boardRaw, memberLocked],
  )
  const wikiCmds = useMemo(
    () => (open && isMember ? buildWikiEntityCommands(wikiPages, memberLocked) : []),
    [open, isMember, wikiPages, memberLocked],
  )
  const artifactCmds = useMemo(
    () => (artifactsRaw ? buildArtifactEntityCommands(artifactsRaw, memberLocked) : []),
    [artifactsRaw, memberLocked],
  )
  const sandboxCmds = useMemo(
    () => (sandboxRaw ? buildSandboxEntityCommands(sandboxRaw) : []),
    [sandboxRaw],
  )

  const allFailures = useMemo<readonly LiveEntityFailure[]>(() => {
    if (!open || !isMember) return []
    const list: LiveEntityFailure[] = []
    const add = (bucket: LiveEntityBucket, message: string | null | undefined) => {
      if (!message) return
      list.push({ bucket, label: BUCKET_LABELS[bucket], message })
    }

    if (rosterObs.kind === 'failed') add('keepers', rosterObs.error.message)
    else if (thrownErrors.keepers) add('keepers', thrownErrors.keepers)

    if (execObs.kind === 'failed') add('tasks', execObs.error.message)
    else if (thrownErrors.tasks) add('tasks', thrownErrors.tasks)

    if (planObs.kind === 'failed') add('goals', planObs.error.message)
    else if (thrownErrors.goals) add('goals', thrownErrors.goals)

    if (boardObs.kind === 'failed') add('board', boardObs.error.message)
    else if (thrownErrors.board) add('board', thrownErrors.board)

    if (artifactsObs.kind === 'failed') add('artifacts', artifactsObs.error.message)
    else if (thrownErrors.artifacts) add('artifacts', thrownErrors.artifacts)

    if (wikiError) add('wiki', wikiError)
    else if (thrownErrors.wiki) add('wiki', thrownErrors.wiki)

    if (isAdmin) {
      if (sandboxObs.kind === 'failed') {
        add('sandboxes', sandboxObs.error.message)
      } else if (
        sandboxObs.kind === 'value'
        && !('observation' in sandboxObs.data)
        && sandboxObs.data.probe.kind.kind === 'known'
        && sandboxObs.data.probe.kind.code === 'error'
      ) {
        add('sandboxes', sandboxObs.data.probe.error ?? '샌드박스 상태를 측정하지 못했습니다.')
      } else if (thrownErrors.sandboxes) {
        add('sandboxes', thrownErrors.sandboxes)
      }
    }

    return list
  }, [open, isMember, isAdmin, rosterObs, execObs, planObs, boardObs, artifactsObs, sandboxObs, wikiError, thrownErrors])

  const failures = useMemo(
    () => allFailures.filter((item) => bucketMatchesScope(item.bucket, effectiveScope)),
    [allFailures, effectiveScope],
  )

  const entities = useMemo<LiveEntityCommandSet>(() => {
    if (!open || !isMember) return EMPTY_ENTITY_COMMAND_SET
    return {
      all: [
        ...keeperCmds.all,
        ...goalCmds,
        ...taskCmds,
        ...boardCmds,
        ...wikiCmds,
        ...artifactCmds,
        ...sandboxCmds,
      ],
      primary: [
        ...keeperCmds.primary,
        ...goalCmds,
        ...taskCmds,
        ...boardCmds,
        ...wikiCmds,
        ...artifactCmds,
        ...sandboxCmds,
      ],
    }
  }, [open, isMember, keeperCmds, goalCmds, taskCmds, boardCmds, wikiCmds, artifactCmds, sandboxCmds])

  const runBuckets = (
    buckets: readonly ('keepers' | 'work' | 'board' | 'artifacts' | 'wiki' | 'sandboxes')[],
    reason: 'mount' | 'manual',
  ) => {
    const controller = sessionAbortRef.current
    const startEpoch = currentSessionEpoch()
    if (!controller || controller.signal.aborted || !isEpochCurrent(startEpoch)) return

    const clearThrown = (keys: readonly LiveEntityBucket[]) => {
      setThrownErrors((prev) => {
        let changed = false
        const next: Partial<Record<LiveEntityBucket, string>> = { ...prev }
        for (const k of keys) {
          if (next[k] !== undefined) {
            delete next[k]
            changed = true
          }
        }
        return changed ? next : prev
      })
    }

    const recordThrown = (keys: readonly LiveEntityBucket[], cause: unknown) => {
      const msg = cause instanceof Error ? cause.message : String(cause)
      setThrownErrors((prev) => {
        const next: Partial<Record<LiveEntityBucket, string>> = { ...prev }
        for (const k of keys) next[k] = msg
        return next
      })
    }

    const launch = (
      bucketKey: string,
      errorBuckets: readonly LiveEntityBucket[],
      run: () => Promise<boolean>,
    ) => {
      const key = `${startEpoch}:${bucketKey}`
      if (reason !== 'manual' && filledRef.current.has(key)) return
      if (inFlightKeysRef.current.has(key)) return
      inFlightKeysRef.current.add(key)
      clearThrown(errorBuckets)
      setLoading(true)

      void run()
        .then((succeeded) => {
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
          if (succeeded) {
            filledRef.current.add(key)
          } else {
            filledRef.current.delete(key)
          }
        })
        .catch((cause) => {
          filledRef.current.delete(key)
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
          recordThrown(errorBuckets, cause)
        })
        .finally(() => {
          inFlightKeysRef.current.delete(key)
          if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return
          if (inFlightKeysRef.current.size === 0) {
            setLoading(false)
          }
        })
    }

    const isWarm = (key: string): boolean => {
      const obs = resourceCache.peek(key)
      return obs?.kind === 'value' && !obs.stale
    }

    for (const bucket of buckets) {
      switch (bucket) {
        case 'keepers':
          if (reason !== 'manual' && isWarm(keeperRosterSources.listing)) break
          launch('keepers', ['keepers'], async () => {
            await loadKeeperRoster(reason)
            return resourceCache.peek<KeeperListing>(keeperRosterSources.listing)?.kind === 'value'
          })
          break
        case 'work':
          if (reason !== 'manual' && isWarm(executionKey) && isWarm(planningKey)) break
          launch('work', ['tasks', 'goals'], async () => {
            await loadTaskSources(reason)
            return resourceCache.peek<ExecutionTasks>(executionKey)?.kind === 'value'
              && resourceCache.peek<PlanningTasks>(planningKey)?.kind === 'value'
          })
          break
        case 'board':
          if (reason !== 'manual' && isWarm(BOARD_FEED_CACHE_KEY)) break
          launch('knowledge:board', ['board'], async () => {
            const res = await readBoardFeed(reason)
            return res !== null && resourceCache.peek<BoardFeedCache>(BOARD_FEED_CACHE_KEY)?.kind === 'value'
          })
          break
        case 'artifacts':
          if (reason !== 'manual' && isWarm(PUBLISHED_ARTIFACTS_LIST_KEY)) break
          launch('knowledge:artifacts', ['artifacts'], async () => {
            const res = await readPublishedArtifactsList(reason)
            return res.kind === 'value'
          })
          break
        case 'wiki':
          launch('knowledge:wiki', ['wiki'], async () => {
            setWikiError(null)
            const res = await fetchRelayQuery<WikiTabIndexQuery>(
              wikiTabIndexQuery,
              wikiPageQueryVariables(DEFAULT_WIKI_PAGE_FILTERS),
              { signal: controller.signal },
            )
            if (!isEpochCurrent(startEpoch) || controller.signal.aborted) return false
            if (res.ok) {
              setWikiError(null)
              setWikiRev((v) => v + 1)
              return true
            }
            if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
              setWikiError(res.error.message)
            }
            return false
          })
          break
        case 'sandboxes':
          if (!isAdmin) break
          if (reason !== 'manual' && isWarm(SANDBOXES_KEY)) break
          launch('sandboxes', ['sandboxes'], async () => {
            await loadSandboxFleet(reason)
            const obs = resourceCache.peek<SandboxFleetRead>(SANDBOXES_KEY)
            if (obs?.kind !== 'value') return false
            if ('observation' in obs.data) return false
            return !(obs.data.probe.kind.kind === 'known' && obs.data.probe.kind.code === 'error')
          })
          break
      }
    }

    if (inFlightKeysRef.current.size === 0) {
      setLoading(false)
    }
  }

  // Lazy background fill — NEVER runs when opened with empty query and `all` scope,
  // nor for server-only `:file` / `~memo` scopes or local-only `>` commands.
  useEffect(() => {
    if (
      !open
      || !isMember
      || effectiveScope === 'commands'
      || effectiveScope === 'files'
      || effectiveScope === 'memos'
    ) {
      return
    }
    const isScoped = effectiveScope !== 'all'
    const hasQuery = term.length > 0
    if (!isScoped && !hasQuery) {
      return
    }

    const debounceMs = isScoped ? 0 : UNPREFIXED_FILL_DEBOUNCE_MS
    const triggerFill = () => {
      const wanted: ('keepers' | 'work' | 'board' | 'artifacts' | 'wiki' | 'sandboxes')[] = []
      if (effectiveScope === 'keepers' || effectiveScope === 'all') wanted.push('keepers')
      if (effectiveScope === 'tasks' || effectiveScope === 'goals' || effectiveScope === 'all') wanted.push('work')
      if (effectiveScope === 'knowledge' || effectiveScope === 'all') wanted.push('board', 'artifacts', 'wiki')
      if (isAdmin && (effectiveScope === 'sandboxes' || effectiveScope === 'all')) wanted.push('sandboxes')
      runBuckets(wanted, 'mount')
    }

    if (debounceMs === 0) {
      triggerFill()
      return
    }

    const timer = setTimeout(triggerFill, debounceMs)
    return () => {
      clearTimeout(timer)
    }
  }, [open, isMember, isAdmin, effectiveScope, term, epoch])

  const retryFailed = () => {
    if (!open || !isMember || failures.length === 0) return
    const toRetry = new Set<'keepers' | 'work' | 'board' | 'artifacts' | 'wiki' | 'sandboxes'>()
    for (const f of failures) {
      switch (f.bucket) {
        case 'keepers': toRetry.add('keepers'); break
        case 'tasks':
        case 'goals': toRetry.add('work'); break
        case 'board': toRetry.add('board'); break
        case 'artifacts': toRetry.add('artifacts'); break
        case 'wiki': toRetry.add('wiki'); break
        case 'sandboxes': toRetry.add('sandboxes'); break
      }
    }
    runBuckets([...toRetry], 'manual')
  }

  return {
    entities,
    loading: loading && effectiveScope !== 'commands' && effectiveScope !== 'files' && effectiveScope !== 'memos',
    failures,
    retryFailed,
  }
}
