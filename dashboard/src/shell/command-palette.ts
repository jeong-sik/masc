/**
 * Raycast-Style Universal Command Palette (`⌘K` / `Ctrl+K`).
 *
 * Lazily loaded on first `⌘K` open so `@leeoniya/ufuzzy` and command execution
 * schemas stay out of the critical first-load JS chunk.
 */

import '../styles/features/command-palette.css'
import { html } from '../lib/html'
import { connectorSetupPath, connectorTimelineTarget, patchbayPath, patchbayTriggersPath, ROUTE, RUNTIME_TOML_PATH, settingsSearchPath, VM_INTERNET_PATH } from '../routes/paths'
import { useBackdropPress } from '../lib/backdrop-press'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy, type BilingualCopy } from '../lib/copy'
import { SETTINGS_PAGES, settingsPagePath } from '../workspaces/settings/settings-catalog'
import { isDismissEscape, isImeComposing, isUnmodifiedKeyDown } from '../lib/keyboard'
import {
  Fragment,
  type ReactElement,
  type RefObject,
  useEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { useFocusScope } from '../lib/use-focus-scope'
import {
  authSession,
  bootstrapAuthSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  currentSessionEpoch,
  type AuthSession,
} from '../core/auth'
import { rereadMountedViews, startObserverStream } from '../core/observer'
import { useShortcutHandler } from '../core/shortcut-dispatcher'
import { apiGet } from '../core/transport'
import { signOut } from './sign-out'
import type {
  CommandSearchItem,
  CommandSearchMatch,
} from '../components/primitives/command-search'
import {
  PALETTE_SCOPE_CHIPS,
  createPaletteSearchIndex,
  groupPaletteMatches,
  matchesPaletteScope,
  parsePaletteQuery,
  sectionOfPaletteCommand,
  useLivePaletteEntities,
  type PaletteScope,
  type PaletteSectionId,
} from './command-palette-entities'
import {
  mergeGlobalSearchMatches,
  useGlobalPaletteSearch,
} from './command-palette-global-search'
import {
  CMDK_MRU_MAX_SHOWN,
  readPaletteMru,
  recordPaletteMru,
  resolveMruCommands,
} from './command-palette-mru'
import {
  KEEPER_TIMELINE,
  ROUTE_MANIFEST,
  SETTINGS_MEMBER_PAGES,
  WORKSPACE_NAV_BY_ID,
  currentRoute,
  isKeeperTimeline,
  isRouteLockedForSession,
  isSubtabActive,
  navigate,
  resolveRoute,
  type APlusRouteEntry,
} from '../routes/router'
import { menuPath, screenName } from '../routes/screen-name'
import type { WorkspaceId } from '../workspaces/types'
import { ShellIcon } from './icons'
import {
  DEFAULT_USER_PREFS,
  DENSITY_PREFS,
  USER_PREFS_LIMITS,
  cycleDensityPref,
  stepUiScale,
  updateUserPrefs,
  userPrefs,
  activeContrast,
  activeTheme,
  contrastHidesArtwork,
} from '../lib/user-prefs'
import { DENSITY_NAME, THEME_LABEL, isPictureTheme, scalePercent } from '../lib/appearance-names'
import { selectedChoice, themeMenu } from '../lib/local-palettes'
import {
  closeCommandPalette,
  commandPaletteOpen,
  isMobileViewport,
  openConnectionPanel,
  pushShellToast,
  recordIncident,
  toggleHighContrast,
  toggleIncidentsOverlay,
  toggleNotificationsOverlay,
  toggleQueueContextOverlay,
  toggleRail,
  toggleShortcutHelp,
  toggleThemeMode,
} from './shell-state'

export type CommandGroup =
  | 'Route'
  | 'Account'
  | 'Setting'
  | 'Theme'
  | 'Action'
  | 'Keeper'
  | 'Task'
  | 'Goal'
  | 'Board'
  | 'Wiki'
  | 'Artifact'
  | 'File'
  | 'Memo'
  | 'Sandbox'

export interface PaletteCommand extends CommandSearchItem {
  readonly group: CommandGroup
  readonly subtitle?: string
  readonly destination?: string
  readonly shortcut?: string
  readonly locked?: boolean
  readonly run: () => unknown
}

/** Settings pages with an entry of their own among the routes or below. */
const PAGES_LISTED_ELSEWHERE: ReadonlySet<string> = new Set([...SETTINGS_MEMBER_PAGES.map((page) => page.subroute), 'storage', 'file'])

/** What a row says it belongs to. A screen says the menu it is under. */
const GROUP_NAME = {
  Theme: { ko: '화면 표시', en: 'Appearance' },
  Action: { ko: '실행', en: 'Action' },
} as const satisfies Partial<Record<CommandGroup, BilingualCopy>>

const menuName = (workspace: WorkspaceId): string => resolveCopy(WORKSPACE_NAV_BY_ID[workspace].labelCopy)

function announceTheme(): void {
  const choice = selectedChoice(userPrefs.peek())
  const name = resolveCopy(choice.name)
  const hidden = (isPictureTheme(choice.base) || choice.key !== choice.base) && contrastHidesArtwork.peek()
  pushShellToast(resolveCopy({
    ko: hidden ? `${name} 테마를 골랐습니다. 대비 설정에 따라 그림과 팔레트는 숨깁니다.` : `${name} 테마를 적용했습니다.`,
    en: hidden ? `${name} selected. Contrast settings hide the artwork and palette.` : `${name} theme applied.`,
  }), 'info')
}

/** Every name on the menu that leads to a screen, in both languages: the menu, the tab and the screen itself. */
function menuNames(entry: APlusRouteEntry): readonly string[] {
  const { ko, en } = menuPath(entry.path)
  const tab = WORKSPACE_NAV_BY_ID[entry.workspace].subtabs.find((item) => isSubtabActive(item, entry.subroute))
  return tab ? [ko, en, tab.labelCopy.ko, tab.labelCopy.en] : [ko, en]
}

/** How many unread items the digest notice names; it counts the others. */
const UNREAD_NAMES_IN_NOTICE = 2

export function buildPaletteCommands(session: AuthSession, mobile = false): readonly PaletteCommand[] {
  const cmds: PaletteCommand[] = []
  const adminLocked = isRouteLockedForSession('admin', session)

  for (const entry of ROUTE_MANIFEST) {
    const locked = isRouteLockedForSession(entry.access, session)
    const group = entry.workspace === 'account' ? 'Account'
      : entry.workspace === 'settings' ? 'Setting' : 'Route'
    cmds.push({
      id: group === 'Account' ? `account:${entry.subroute}` : `route:${entry.id}`,
      label: screenName(resolveRoute(entry.path)),
      category: menuName(entry.workspace),
      keywords: [...entry.keywords, ...menuNames(entry), entry.path, `${group}:`],
      group,
      destination: entry.path,
      locked,
      run: () => navigate(entry.path),
    })
  }

  if (canAccessAdmin(session)) cmds.push({
    id: 'route:vm-internet',
    label: resolveCopy({ ko: 'VM 인터넷 · 긴급 차단으로 이동', en: 'VM internet · Go to emergency cutoff' }),
    category: menuName('observability'),
    keywords: ['Firecracker', 'VM', '인터넷', '긴급 차단', '비상', '이머전시', 'internet', 'emergency', 'kill switch', 'offline'],
    group: 'Route',
    destination: VM_INTERNET_PATH,
    locked: false,
    run: () => navigate(VM_INTERNET_PATH),
  })

  const rack = patchbayPath()
  cmds.push({
    id: 'route:patchbay',
    label: 'Patchbay',
    category: menuName('lanes'),
    keywords: ['patchbay', '패치베이', 'patch', '모델 흐름', 'model graph', '패널 심의', 'cable', 'wake', 'trigger', '케이블', '깨우기', '연결', '트리거'],
    group: 'Route',
    destination: rack,
    locked: isRouteLockedForSession('member', session),
    run: () => navigate(rack),
  })
  cmds.push({
    id: 'route:keeper-connector-timeline',
    label: resolveCopy(NAV_ACCESS_COPY.connectorTimeline),
    category: menuName('keepers'),
    keywords: ['connector', 'timeline', '커넥터', '타임라인', '피드', '연결', '서비스', '호출', '시간순', 'HITL', 'AskUser', '결정', KEEPER_TIMELINE.path],
    group: 'Route',
    destination: KEEPER_TIMELINE.path,
    locked: isRouteLockedForSession(KEEPER_TIMELINE.access, session),
    run: () => navigate(KEEPER_TIMELINE.path),
  })
  cmds.push({
    id: 'route:connector-setup',
    label: '연결 추가',
    category: menuName('keepers'),
    keywords: ['add connection', 'connector', '커넥터', '서비스', '연결 추가', '메신저', '외부 도구', 'Webhook', '기기'],
    group: 'Route',
    destination: connectorSetupPath(),
    locked: !canManageWorkspaceContent(session),
    run: () => {
      const route = currentRoute.peek()
      if (isKeeperTimeline(route)) {
        return navigate(connectorSetupPath(connectorTimelineTarget(route.query), route.query.scope === 'personal'), { replace: true })
      }
      return navigate(connectorSetupPath())
    },
  })
  cmds.push({
    id: 'route:patchbay-trigger-setup',
    label: 'Webhook·기기 연결',
    category: menuName('lanes'),
    keywords: ['webhook', 'trigger', 'signal', '웹훅', '트리거', '신호', '기기', '패치베이'],
    group: 'Route',
    destination: patchbayTriggersPath(),
    locked: !canManageWorkspaceContent(session),
    run: () => navigate(patchbayTriggersPath()),
  })
  for (const page of SETTINGS_PAGES) {
    if (PAGES_LISTED_ELSEWHERE.has(page.id)) continue
    const path = settingsPagePath(page.id)
    cmds.push({
      id: `setting:${page.id}`,
      label: resolveCopy(page.title),
      category: menuName(resolveRoute(path).workspace),
      keywords: ['setting:', '설정', page.title.ko, page.title.en, page.about.ko, ...page.sections.flatMap(({ title }) => [title.ko, title.en])],
      group: 'Setting',
      destination: path,
      locked: adminLocked,
      run: () => navigate(path),
    })
  }
  cmds.push({
    id: 'setting:toml',
    label: 'runtime.toml 편집',
    category: menuName('settings'),
    keywords: ['setting:', 'config', '설정 원문', '고급', 'parameters'],
    group: 'Setting',
    destination: RUNTIME_TOML_PATH,
    locked: adminLocked,
    run: () => navigate(RUNTIME_TOML_PATH),
  })

  cmds.push({
    id: 'account:reload-session',
    label: '세션 새로고침',
    category: menuName('account'),
    keywords: ['account', 'session', 'refresh', 'auth', 'csrf', '재조회'],
    group: 'Account',
    run: async () => {
      await bootstrapAuthSession()
      void startObserverStream()
      pushShellToast('세션 상태를 다시 확인했습니다.', 'info')
    },
  })

  if (session.kind === 'signed_in') {
    const epoch = currentSessionEpoch()
    cmds.push({
      id: 'account:sign-out',
      label: '로그아웃',
      category: menuName('account'),
      keywords: ['account', 'sign out', 'logout', 'signout', '로그아웃'],
      group: 'Account',
      run: () => signOut(epoch, () => navigate(ROUTE.account)),
    })
  }

  // Theme and personal preferences
  const currentTheme = activeTheme.peek()
  const currentContrast = activeContrast.peek()
  const currentPrefs = userPrefs.peek()
  const { step, min, max } = USER_PREFS_LIMITS.uiScale
  const scale = scalePercent(currentPrefs.uiScale)
  const announceScale = (value: number) => pushShellToast(resolveCopy({
    ko: `전체 크기 ${scalePercent(value)}`,
    en: `Interface size ${scalePercent(value)}`,
  }), 'info')

  cmds.push(
    {
      id: 'theme:toggle',
      label: currentTheme === 'dark'
        ? resolveCopy({ ko: '밝은 테마로 전환', en: 'Switch to light theme' })
        : resolveCopy({ ko: '어두운 테마로 전환', en: 'Switch to dark theme' }),
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['theme', 'switch', 'dark', 'light', 'paper', 'slate', '테마', '라이트', '다크'],
      group: 'Theme',
      run: () => {
        toggleThemeMode()
        announceTheme()
      },
    },
    ...themeMenu(currentPrefs.palettes).map(({ key: theme, name, keywords }) => ({
      id: `theme:preset-${theme}`,
      label: `${resolveCopy(THEME_LABEL)} · ${resolveCopy(name)}`,
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['theme', '테마', theme, name.ko, name.en, ...keywords],
      group: 'Theme' as const,
      subtitle: currentPrefs.theme === theme ? resolveCopy({ ko: '사용 중', en: 'Current' }) : undefined,
      run: () => {
        updateUserPrefs({ theme })
        announceTheme()
      },
    })),
    {
      id: 'theme:high-contrast',
      label: currentContrast === 'high'
        ? resolveCopy({ ko: '고대비 끄기', en: 'Turn off high contrast' })
        : resolveCopy({ ko: '고대비 켜기', en: 'Turn on high contrast' }),
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['high-contrast', 'contrast', 'hc', 'high contrast', 'accessibility', 'a11y', '고대비'],
      group: 'Theme',
      run: () => {
        const next = toggleHighContrast()
        pushShellToast(resolveCopy(next === 'high'
          ? { ko: '고대비 켜짐', en: 'High contrast on' }
          : { ko: '고대비 꺼짐', en: 'High contrast off' }), 'info')
      },
    },
    {
      id: 'theme:cycle-density',
      label: `${resolveCopy({ ko: '화면 간격 바꾸기', en: 'Change spacing' })} (${resolveCopy(DENSITY_NAME[currentPrefs.density])})`,
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['density', 'compact', 'normal', 'comfortable', 'spacing', '밀도'],
      group: 'Theme',
      subtitle: DENSITY_PREFS.map(key => resolveCopy(DENSITY_NAME[key])).join(' → '),
      run: () => {
        const next = resolveCopy(DENSITY_NAME[cycleDensityPref()])
        pushShellToast(resolveCopy({ ko: `화면 간격 ${next}`, en: `Spacing · ${next}` }), 'info')
      },
    },
    {
      id: 'theme:zoom-in',
      label: resolveCopy({ ko: `화면 확대 (${scale})`, en: `Zoom in (${scale})` }),
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['zoom', 'scale', 'font', 'bigger', '확대', '글꼴'],
      group: 'Theme',
      subtitle: resolveCopy({
        ko: `+${scalePercent(step)} (최대 ${scalePercent(max)})`,
        en: `+${scalePercent(step)} (up to ${scalePercent(max)})`,
      }),
      run: () => announceScale(stepUiScale(step)),
    },
    {
      id: 'theme:zoom-out',
      label: resolveCopy({ ko: `화면 축소 (${scale})`, en: `Zoom out (${scale})` }),
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['zoom', 'scale', 'font', 'smaller', '축소', '글꼴'],
      group: 'Theme',
      subtitle: resolveCopy({
        ko: `-${scalePercent(step)} (최소 ${scalePercent(min)})`,
        en: `-${scalePercent(step)} (down to ${scalePercent(min)})`,
      }),
      run: () => announceScale(stepUiScale(-step)),
    },
    {
      id: 'theme:zoom-reset',
      label: resolveCopy({ ko: '화면 배율 초기화', en: 'Reset zoom' }),
      category: resolveCopy(GROUP_NAME.Theme),
      keywords: ['zoom', 'scale', 'reset', scalePercent(DEFAULT_USER_PREFS.uiScale), '초기화'],
      group: 'Theme',
      subtitle: resolveCopy({ ko: `현재 ${scale}`, en: `Currently ${scale}` }),
      run: () => {
        const updated = updateUserPrefs({ uiScale: DEFAULT_USER_PREFS.uiScale })
        announceScale(updated.uiScale)
      },
    },
  )

  // The rail is replaced by bottom navigation on mobile.
  if (!mobile) {
    cmds.push({
      id: 'action:toggle-rail',
      label: '사이드바 접기·펼치기',
      category: resolveCopy(GROUP_NAME.Action),
      keywords: ['toggle navigation rail', 'sidebar', 'collapse', 'expand', '사이드바'],
      group: 'Action',
      shortcut: 'B',
      run: () => toggleRail(),
    })
    cmds.push({
      id: 'action:shortcut-help',
      label: resolveCopy(NAV_ACCESS_COPY.shortcutHelp, currentUiLang()),
      category: resolveCopy(GROUP_NAME.Action),
      keywords: ['shortcut', 'shortcuts', 'help', 'keymap', '단축키', '도움말', '?'],
      group: 'Action',
      shortcut: '?',
      run: () => toggleShortcutHelp(),
    })
  }

  // Direct actions
  cmds.push(
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:queue-context',
          label: resolveCopy(NAV_ACCESS_COPY.queueContext),
          category: resolveCopy(GROUP_NAME.Action),
          keywords: ['quick-peek', 'queue', 'context', 'ctx', 'peek', '큐', '컨텍스트'],
          group: 'Action' as const,
          run: toggleQueueContextOverlay,
        }]
      : []),
    {
      id: 'action:incidents',
      label: resolveCopy(NAV_ACCESS_COPY.incidents),
      category: resolveCopy(GROUP_NAME.Action),
      keywords: ['incidents', 'incident', 'error', 'alert', 'ch3', '장애', '이력'],
      group: 'Action',
      shortcut: 'I',
      run: () => toggleIncidentsOverlay(),
    },
    {
      id: 'action:notifications',
      label: resolveCopy(NAV_ACCESS_COPY.notifications),
      category: resolveCopy(GROUP_NAME.Action),
      keywords: ['notification', 'notifications', 'news', 'bell', '소식'],
      group: 'Action',
      run: () => toggleNotificationsOverlay(),
    },
    {
      id: 'action:connection',
      label: '연결과 빌드',
      category: resolveCopy(GROUP_NAME.Action),
      keywords: ['connection', 'build', 'version', 'server', 'sse', 'live', '버전', '실시간', '서버'],
      group: 'Action',
      run: () => openConnectionPanel(),
    },
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:reread',
          label: '화면 다시 읽기',
          category: resolveCopy(GROUP_NAME.Action),
          keywords: ['refresh', 'reload', 'reread', '새로고침', '갱신'],
          group: 'Action' as const,
          run: () => {
            if (!canAccessMemberWorkspace(authSession.peek())) return
            rereadMountedViews()
            pushShellToast('화면을 다시 읽습니다.', 'info')
          },
        }]
      : []),
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:reconnect-observer',
          label: '실시간 관측 다시 연결',
          category: resolveCopy(GROUP_NAME.Action),
          keywords: ['sse', 'observer', 'reconnect', 'live', '재연결'],
          group: 'Action' as const,
          run: () => {
            if (!canAccessMemberWorkspace(authSession.peek())) {
              pushShellToast('로그인된 세션에서만 Observer SSE를 재연결할 수 있습니다.', 'info')
              return
            }
            void startObserverStream()
            pushShellToast('Observer SSE 재연결을 시작했습니다.', 'info')
          },
        }]
      : []),
    {
      id: 'action:operator-snapshot-check',
      label: '운영 요약 조회',
      category: resolveCopy(GROUP_NAME.Action),
      keywords: ['operator', 'digest', 'probe', 'health', '운영자'],
      group: 'Action',
      locked: adminLocked,
      run: async () => {
        if (!canAccessAdmin(authSession.peek())) {
          pushShellToast('운영자 다이제스트 조회는 관리자 전용입니다.', 'info')
          return
        }
        const res = await apiGet<Record<string, unknown>>('/api/v1/operator/digest')
        if (!res.ok) {
          recordIncident({
            severity: 'warn',
            source: 'command-palette',
            summary: `Operator digest returned ${res.error.status ?? res.error.kind}`,
            detail: res.error.message,
          })
          pushShellToast(`운영자 다이제스트 조회 실패: ${res.error.message}`, 'warning')
          return
        }
        const status = typeof res.value?.health === 'string'
          ? res.value.health
          : typeof res.value?.status === 'string'
            ? res.value.status
            : 'ok'
        const unread = Array.isArray(res.value?.read_errors) ? res.value.read_errors.map(String) : []
        if (unread.length > 0) {
          const more = unread.length - UNREAD_NAMES_IN_NOTICE
          const names = unread.slice(0, UNREAD_NAMES_IN_NOTICE).join(', ')
          pushShellToast(`Operator digest: ${status}, 읽지 못한 항목: ${names}${more > 0 ? ` 외 ${more}건` : ''}`, 'warning')
          return
        }
        pushShellToast(`Operator digest: ${status}`, 'success')
      },
    },
  )

  return cmds
}

/** The last row of a search. The commands name pages; this one hands the words to the search over every setting. */
export function settingsSearchCommand(session: AuthSession, query: string): PaletteCommand | null {
  const words = query.trim()
  if (words === '' || isRouteLockedForSession('admin', session)) return null
  const path = settingsSearchPath(words)
  return {
    id: 'setting:search',
    label: `설정에서 「${words}」 찾기`,
    category: menuName('settings'),
    group: 'Setting',
    destination: path,
    run: () => navigate(path),
  }
}

function renderHighlightedLabel(label: string, ranges: readonly [number, number][]): ReactElement {
  if (ranges.length === 0) return html`<span>${label}</span>`
  const parts: (string | ReactElement)[] = []
  let cursor = 0
  // Repeated or overlapping search terms must not repeat the matched text.
  for (const [from, end] of ranges) {
    const start = Math.max(from, cursor)
    if (start > cursor) parts.push(label.slice(cursor, start))
    if (end > start) {
      parts.push(html`<mark key=${start} className="ap-cmdk-mark">${label.slice(start, end)}</mark>`)
      cursor = end
    }
  }
  if (cursor < label.length) parts.push(label.slice(cursor))
  return html`<span>${parts}</span>`
}

/** Balanced per-section caps when browsing `all` with an empty query. */
const EMPTY_SECTION_CAPS: Readonly<Record<Exclude<PaletteSectionId, 'recent'>, number>> = {
  keepers: 6,
  goals_tasks: 6,
  knowledge: 6,
  files: 6,
  memos: 6,
  sandboxes: 4,
  routes: 8,
  settings: 6,
  actions: 6,
}

/** Max rows rendered when narrowed to a single scope chip or an active search query. */
const SCOPED_BROWSE_LIMIT = 40
const SEARCH_RESULT_LIMIT = 40

/**
 * Cap items evenly per section on empty `all` open so huge live rosters (67+ Keepers,
 * 200+ Tasks) never starve Routes/Settings/Actions or mount hundreds of DOM nodes.
 * Within multi-entity sections (`goals_tasks`, `knowledge`), ensure each present entity
 * kind gets fair initial slots before filling the remaining section budget.
 */
function buildEmptyUnscopedRows(
  primaryEntities: readonly PaletteCommand[],
  staticCommands: readonly PaletteCommand[],
  recentIds: ReadonlySet<string>,
): {
  readonly items: readonly PaletteCommand[]
  readonly sectionTotals: Readonly<Partial<Record<PaletteSectionId, number>>>
  readonly hiddenCount: number
} {
  const bySection = new Map<Exclude<PaletteSectionId, 'recent'>, PaletteCommand[]>()
  const addPool = (list: readonly PaletteCommand[]) => {
    for (let i = 0; i < list.length; i += 1) {
      const cmd = list[i]!
      if (recentIds.has(cmd.id)) continue
      const sec = sectionOfPaletteCommand(cmd)
      if (sec === 'recent') continue
      const bucket = bySection.get(sec)
      if (bucket) bucket.push(cmd)
      else bySection.set(sec, [cmd])
    }
  }
  addPool(primaryEntities)
  addPool(staticCommands)

  const pickBalanced = (items: readonly PaletteCommand[], cap: number): readonly PaletteCommand[] => {
    if (items.length <= cap) return items
    const byGroup = new Map<CommandGroup, PaletteCommand[]>()
    for (const item of items) {
      const list = byGroup.get(item.group)
      if (list) list.push(item)
      else byGroup.set(item.group, [item])
    }
    if (byGroup.size <= 1) return items.slice(0, cap)
    const groups = [...byGroup.values()]
    const cursors = groups.map(() => 0)
    const picked: PaletteCommand[] = []
    while (picked.length < cap) {
      let progressed = false
      for (let g = 0; g < groups.length && picked.length < cap; g += 1) {
        const list = groups[g]!
        const idx = cursors[g]!
        if (idx < list.length) {
          picked.push(list[idx]!)
          cursors[g] = idx + 1
          progressed = true
        }
      }
      if (!progressed) break
    }
    return picked
  }

  const out: PaletteCommand[] = []
  const sectionTotals: Partial<Record<PaletteSectionId, number>> = {}
  let totalAvailable = 0

  for (const [sec, list] of bySection) {
    const cap = EMPTY_SECTION_CAPS[sec]
    sectionTotals[sec] = list.length
    totalAvailable += list.length
    const chosen = pickBalanced(list, cap)
    for (let i = 0; i < chosen.length; i += 1) {
      out.push(chosen[i]!)
    }
  }

  return {
    items: out,
    sectionTotals,
    hiddenCount: Math.max(0, totalAvailable - out.length),
  }
}

/** Suppress redundant row category chips when the section header already names the single kind. */
function shouldShowCategoryTag(
  sectionId: PaletteSectionId,
  sectionLabel: string,
  item: PaletteCommand,
): boolean {
  if (!item.category || item.category === item.label) return false
  if (sectionId === 'keepers' && item.group === 'Keeper') return false
  if (sectionId === 'files' && item.group === 'File') return false
  if (sectionId === 'sandboxes' && item.group === 'Sandbox') return false
  if (sectionId === 'actions' && item.group === 'Action') return false
  if (sectionId === 'settings' && item.category === sectionLabel) return false
  return true
}

/**
 * Thin closed-state shell: when `commandPaletteOpen` is false, subscribes to ZERO
 * entity caches or user-pref signals and performs ZERO work while still preserving
 * held-Enter containment across close (`p1-shortcuts.test.ts`).
 */
export function CommandPalette(): ReactElement | null {
  const open = commandPaletteOpen.value
  const dialogRef = useRef<HTMLDivElement>(null)

  // Dismiss open palette via priority modal layer (above workspace/global/terminal, IME-safe).
  useShortcutHandler(
    'modal',
    (event) => {
      if (!isDismissEscape(event)) return false
      event.preventDefault()
      event.stopPropagation()
      closeCommandPalette()
      return true
    },
    {
      id: 'command-palette',
      enabled: open,
      allowInEditable: true,
      excludeModalElement: () => dialogRef.current,
    },
  )

  // Enter can close the palette on keydown. The next repeat then targets
  // the restored button, so keep ownership of that key through keyup.
  useEffect(() => {
    let heldEnter = false
    const release = () => { heldEnter = false }
    const onKeyUp = (event: KeyboardEvent) => {
      if (event.key === 'Enter') release()
    }
    const onWindowKeyDown = (event: KeyboardEvent) => {
      if (event.key !== 'Enter') return
      const dialog = dialogRef.current
      const valid = !event.defaultPrevented && !isImeComposing(event)
      if (!event.repeat) {
        // A native button accepts Shift+Enter as well. Releasing Shift
        // while still holding Enter must not change who owns that press.
        heldEnter = valid && event.target instanceof Node && !!dialog?.contains(event.target)
          && (event.target instanceof HTMLButtonElement || isUnmodifiedKeyDown(event))
      } else if (heldEnter && valid) {
        event.preventDefault()
        event.stopPropagation()
      }
    }
    window.addEventListener('keydown', onWindowKeyDown, true)
    window.addEventListener('keyup', onKeyUp, true)
    window.addEventListener('blur', release)
    return () => {
      window.removeEventListener('keydown', onWindowKeyDown, true)
      window.removeEventListener('keyup', onKeyUp, true)
      window.removeEventListener('blur', release)
    }
  }, [])

  if (!open) return null
  return html`<${CommandPaletteDialog} dialogRef=${dialogRef} />`
}

function CommandPaletteDialog({ dialogRef }: { readonly dialogRef: RefObject<HTMLDivElement | null> }): ReactElement {
  const session = authSession.value
  const mobile = isMobileViewport.value
  const isMember = canAccessMemberWorkspace(session)
  const isAdmin = canAccessAdmin(session)
  const [query, setQuery] = useState('')
  const [chipScope, setChipScope] = useState<PaletteScope>('all')
  const [sandboxesExpanded, setSandboxesExpanded] = useState(false)
  const [mruIds, setMruIds] = useState<readonly string[]>(() => readPaletteMru())
  const [selection, setSelection] = useState<{
    readonly scopeKey: string
    readonly id: string | null
  }>({ scopeKey: '', id: null })
  const pinnedSelectionRef = useRef<{ scopeKey: string; id: string | null }>({ scopeKey: '', id: null })
  const selectionSourceRef = useRef<'reset' | 'arrow' | 'pointer'>('reset')
  const lastScrollStateRef = useRef<{ scopeKey: string; id: string | null; idx: number }>({
    scopeKey: '',
    id: null,
    idx: -1,
  })
  const inputRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLDivElement>(null)

  useFocusScope({
    containerRef: dialogRef,
    active: true,
    initialFocus: () => inputRef.current,
  })

  useEffect(() => {
    queueMicrotask(() => inputRef.current?.focus())
  }, [])

  const parsed = useMemo(() => parsePaletteQuery(query), [query])
  const effectiveScope: PaletteScope = parsed.hasPrefix ? parsed.scope : chipScope
  const hasTerm = parsed.term !== ''

  const commands = useMemo(
    () => buildPaletteCommands(session, mobile),
    // Recompute on any AuthSession change or theme/contrast/userPrefs changes.
    [session, mobile, activeTheme.value, activeContrast.value, userPrefs.value],
  )

  const {
    entities,
    loading: entitiesLoading,
    failures: entityFailures,
    retryFailed: retryEntityFailures,
  } = useLivePaletteEntities({
    open: true,
    session,
    effectiveScope,
    term: parsed.term,
  })

  const globalSearch = useGlobalPaletteSearch({
    open: true,
    session,
    effectiveScope,
    term: parsed.term,
  })

  const combinedLoading = entitiesLoading || globalSearch.loading
  const combinedErrors = useMemo(() => {
    const list: { readonly label: string; readonly message: string }[] = entityFailures.map((f) => ({
      label: f.label,
      message: f.message,
    }))
    if (globalSearch.error) {
      list.push({ label: '통합 검색', message: globalSearch.error })
    }
    return list
  }, [entityFailures, globalSearch.error])

  const visibleChips = useMemo(
    () => PALETTE_SCOPE_CHIPS.filter((chip) => {
      if (chip.adminOnly && !isAdmin) return false
      if (chip.memberOnly && !isMember) return false
      return true
    }),
    [isMember, isAdmin],
  )

  const fullCatalog = useMemo(
    () => [...entities.all, ...commands],
    [entities.all, commands],
  )

  // Searchable pool depends ONLY on `[fullCatalog, effectiveScope]` — NEVER on `parsed.term`,
  // so typing keystrokes reuses the pre-normalized index without rebuilding haystacks!
  const searchablePool = useMemo(() => {
    if (!hasTerm) return [] as readonly PaletteCommand[]
    if (effectiveScope === 'all') return fullCatalog
    return fullCatalog.filter((cmd) => matchesPaletteScope(cmd, effectiveScope))
  }, [hasTerm, effectiveScope, fullCatalog])

  const searchIndex = useMemo(
    () => (hasTerm ? createPaletteSearchIndex(searchablePool) : null),
    [hasTerm, searchablePool],
  )

  const { sections, tailMatch, flatResults, hiddenCount } = useMemo(() => {
    const isEmptyUnscoped = effectiveScope === 'all' && !parsed.hasPrefix && !hasTerm

    if (isEmptyUnscoped) {
      const recentCmds = resolveMruCommands(mruIds, fullCatalog, CMDK_MRU_MAX_SHOWN)
      const recentIds = new Set(recentCmds.map((c) => c.id))
      const recentMatches: CommandSearchMatch<PaletteCommand>[] = recentCmds.map((item, idx) => ({
        item,
        labelRanges: [],
        score: idx,
      }))
      const { items, sectionTotals, hiddenCount: hidden } = buildEmptyUnscopedRows(
        entities.primary,
        commands,
        recentIds,
      )
      const remaining = items.map((item, idx): CommandSearchMatch<PaletteCommand> => ({
        item,
        labelRanges: [],
        score: idx,
      }))
      const grouped = groupPaletteMatches(remaining, {
        recentMatches,
        orderByBestScore: false,
        sectionTotals,
      })
      const flat = grouped.flatMap((section) => section.matches)
      return {
        sections: grouped,
        tailMatch: null as CommandSearchMatch<PaletteCommand> | null,
        flatResults: flat,
        hiddenCount: hidden,
      }
    }

    if (!hasTerm) {
      // Scoped browsing with empty query (e.g. `@`, `#`, `!`, `>`, or scope chip click):
      // browse clean primary entities (no 4x keeper action repetition) capped at 40 DOM rows.
      const basePool = effectiveScope === 'commands' ? commands : entities.primary
      const scopedAll = basePool.filter((cmd) => matchesPaletteScope(cmd, effectiveScope))
      const sectionTotals: Partial<Record<PaletteSectionId, number>> = {}
      for (const cmd of scopedAll) {
        const sec = sectionOfPaletteCommand(cmd)
        sectionTotals[sec] = (sectionTotals[sec] ?? 0) + 1
      }
      const capped = scopedAll.slice(0, SCOPED_BROWSE_LIMIT)
      const matches: CommandSearchMatch<PaletteCommand>[] = capped.map((item, idx) => ({
        item,
        labelRanges: [],
        score: idx,
      }))
      const grouped = groupPaletteMatches(matches, {
        orderByBestScore: false,
        sectionTotals,
      })
      const flat = grouped.flatMap((section) => section.matches)
      return {
        sections: grouped,
        tailMatch: null as CommandSearchMatch<PaletteCommand> | null,
        flatResults: flat,
        hiddenCount: Math.max(0, scopedAll.length - capped.length),
      }
    }

    const { matches: localFound, totalMatched: localTotalMatched } = searchIndex
      ? searchIndex.search(parsed.term, SEARCH_RESULT_LIMIT)
      : { matches: [] as readonly CommandSearchMatch<PaletteCommand>[], totalMatched: 0 }
    const { matches: mergedFound, extraTotal } = mergeGlobalSearchMatches(
      localFound,
      globalSearch.commands,
      parsed.term,
    )
    const grouped = groupPaletteMatches(mergedFound, { orderByBestScore: true })
    const tailCmd = !parsed.hasPrefix && effectiveScope === 'all'
      ? settingsSearchCommand(session, query)
      : null
    const tail: CommandSearchMatch<PaletteCommand> | null = tailCmd === null
      ? null
      : { item: tailCmd, labelRanges: [], score: mergedFound.length }
    const flat = [
      ...grouped.flatMap((section) => section.matches),
      ...(tail ? [tail] : []),
    ]
    return {
      sections: grouped,
      tailMatch: tail,
      flatResults: flat,
      hiddenCount: Math.max(0, (localTotalMatched + extraTotal) - mergedFound.length),
    }
  }, [effectiveScope, parsed.hasPrefix, parsed.term, hasTerm, mruIds, fullCatalog, entities.primary, commands, searchIndex, globalSearch.commands, session, query])

  const scopeKey = `${chipScope}:${query}`
  const firstId = flatResults[0]?.item.id ?? null
  // Do not auto-pin the synthetic tail fallback (`setting:search`) before real async matches arrive;
  // once real matches land, selection cleanly follows the top real match at index 0.
  const isFallbackOnly = flatResults.length === 1 && tailMatch !== null && firstId === tailMatch.item.id
  const pinCandidateId = isFallbackOnly ? null : firstId

  // Resolve pinned selection without triggering a post-commit second render on every keystroke.
  const activeSelectedId = selection.scopeKey === scopeKey
    ? selection.id
    : pinnedSelectionRef.current.scopeKey === scopeKey && pinnedSelectionRef.current.id !== null
      ? pinnedSelectionRef.current.id
      : firstId

  const selectedIdx = activeSelectedId === null
    ? -1
    : flatResults.findIndex((match) => match.item.id === activeSelectedId)

  useEffect(() => {
    if (pinnedSelectionRef.current.scopeKey !== scopeKey) {
      pinnedSelectionRef.current = { scopeKey, id: pinCandidateId }
    } else if (pinnedSelectionRef.current.id === null && pinCandidateId !== null) {
      pinnedSelectionRef.current = { scopeKey, id: pinCandidateId }
    }
  }, [scopeKey, pinCandidateId])

  useEffect(() => {
    const list = listRef.current
    const prev = lastScrollStateRef.current
    lastScrollStateRef.current = { scopeKey, id: activeSelectedId, idx: selectedIdx }
    if (!list) return

    // Only reset scroll position when the query or scope actually changed — never clobber
    // user wheel scroll when async entity updates arrive for the same query/scope.
    if (prev.scopeKey !== scopeKey) {
      if (list.scrollTop > 0) list.scrollTop = 0
      return
    }

    if (selectedIdx < 0) return

    const selectedShifted = prev.id === activeSelectedId && prev.idx !== selectedIdx
    if (selectionSourceRef.current === 'arrow' || selectedShifted) {
      const selectedEl = list.querySelector(`#ap-cmdk-opt-${selectedIdx}`) as HTMLElement | null
      selectedEl?.scrollIntoView?.({ block: 'nearest' })
    }
  }, [scopeKey, selectedIdx, activeSelectedId])

  const backdrop = useBackdropPress(closeCommandPalette)

  const resetSelection = () => {
    selectionSourceRef.current = 'reset'
    pinnedSelectionRef.current = { scopeKey: '', id: null }
    setSelection({ scopeKey: '', id: null })
  }

  const execute = (cmd: PaletteCommand | undefined) => {
    if (!cmd || cmd.locked) return
    setMruIds(recordPaletteMru(cmd.id))
    closeCommandPalette()
    void cmd.run()
  }

  const selectScopeChip = (target: PaletteScope) => {
    resetSelection()
    if (target === 'all' || effectiveScope === target) {
      setChipScope('all')
      if (parsed.hasPrefix) setQuery(parsed.term)
    } else {
      setChipScope(target)
      if (parsed.hasPrefix) setQuery(parsed.term)
    }
    inputRef.current?.focus()
  }

  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (isImeComposing(event) || !isUnmodifiedKeyDown(event)) return
    if (event.key === 'ArrowDown') {
      event.preventDefault()
      if (flatResults.length === 0) return
      const nextIdx = selectedIdx < 0 ? 0 : (selectedIdx + 1) % flatResults.length
      const nextId = flatResults[nextIdx]?.item.id ?? null
      selectionSourceRef.current = 'arrow'
      pinnedSelectionRef.current = { scopeKey, id: nextId }
      setSelection({ scopeKey, id: nextId })
      return
    }
    if (event.key === 'ArrowUp') {
      event.preventDefault()
      if (flatResults.length === 0) return
      const nextIdx = selectedIdx < 0
        ? flatResults.length - 1
        : (selectedIdx - 1 + flatResults.length) % flatResults.length
      const nextId = flatResults[nextIdx]?.item.id ?? null
      selectionSourceRef.current = 'arrow'
      pinnedSelectionRef.current = { scopeKey, id: nextId }
      setSelection({ scopeKey, id: nextId })
      return
    }
    if (event.key === 'Enter') {
      event.preventDefault()
      // Never execute a replacement row if the pinned command ID disappeared during a live update.
      if (!event.repeat && selectedIdx >= 0) execute(flatResults[selectedIdx]?.item)
    }
  }

  let runningIndex = 0
  const renderOption = (
    match: CommandSearchMatch<PaletteCommand>,
    showCategory: boolean,
  ) => {
    const idx = runningIndex++
    const { item, labelRanges } = match
    const selected = idx === selectedIdx
    // A phone has no keyboard to press a shortcut with.
    const shortcut = mobile ? undefined : item.shortcut
    return html`
      <button
        key=${item.id}
        id=${`ap-cmdk-opt-${idx}`}
        type="button"
        role="option"
        tabIndex=${-1}
        aria-selected=${selected ? 'true' : 'false'}
        className=${`ap-cmdk-item${selected ? ' is-selected' : ''}${item.locked ? ' is-locked' : ''}`}
        aria-disabled=${item.locked || undefined}
        title=${item.destination}
        data-command-id=${item.id}
        onMouseDown=${(event: ReactMouseEvent) => {
          if (event.button === 0) event.preventDefault()
        }}
        onMouseMove=${() => {
          if (activeSelectedId === item.id) return
          selectionSourceRef.current = 'pointer'
          pinnedSelectionRef.current = { scopeKey, id: item.id }
          setSelection({ scopeKey, id: item.id })
        }}
        onClick=${() => execute(item)}
      >
        <div className="ap-cmdk-item-main">
          ${showCategory && html`<span className="ap-cmdk-group">${item.category}</span>`}
          <span className="ap-cmdk-label">
            ${renderHighlightedLabel(item.label, labelRanges)}
          </span>
          ${item.locked && html`<${ShellIcon} name="lock" size=${12} />`}
        </div>
        ${(item.locked || shortcut || item.subtitle) && html`
          <div className="ap-cmdk-item-meta">
            ${(item.locked || item.subtitle) && html`
              <span className="ap-cmdk-sub">${item.locked ? '권한 필요' : item.subtitle}</span>
            `}
            ${shortcut && html`<kbd className="ap-kbd">${shortcut}</kbd>`}
          </div>
        `}
      </button>
    `
  }

  return html`
    <div
      className="cmdk-backdrop"
      role="presentation"
      data-testid="command-palette-backdrop"
      ...${backdrop}
    >
      <div
        ref=${dialogRef}
        className="ap-cmdk-dialog"
        role="dialog"
        aria-modal="true"
        aria-label="명령 팔레트"
      >
        <div className="ap-cmdk-input-row">
          <${ShellIcon} name="search" size=${16} className="ap-cmdk-search-icon" />
          <input
            ref=${inputRef}
            type="text"
            className="ap-cmdk-input"
            role="combobox"
            aria-label="명령 검색"
            aria-describedby=${mobile ? undefined : 'ap-cmdk-keys'}
            aria-expanded=${flatResults.length > 0}
            aria-controls=${flatResults.length > 0 ? 'ap-cmdk-list' : undefined}
            aria-activedescendant=${selectedIdx >= 0 ? `ap-cmdk-opt-${selectedIdx}` : undefined}
            aria-autocomplete="list"
            placeholder=${isMember ? '화면, @Keeper, #Task, !Goal, :file, ~memo, >명령 검색…' : '화면, 계정, 설정 검색…'}
            value=${query}
            onKeyDown=${onKeyDown}
            onInput=${(event: SyntheticEvent) => {
              const nextVal = (event.currentTarget as HTMLInputElement).value
              resetSelection()
              setQuery(nextVal)
              if (parsePaletteQuery(nextVal).hasPrefix) setChipScope('all')
            }}
          />
          <button type="button" className="ap-cmdk-close" aria-label=${mobile ? '명령 팔레트 닫기' : '명령 팔레트 닫기 (Esc)'}
            onClick=${closeCommandPalette}>
            ${mobile ? html`<${ShellIcon} name="x" size=${16} />` : html`<kbd className="ap-kbd">Esc</kbd>`}
          </button>
        </div>

        ${isMember && html`
          <div className="ap-cmdk-scopes" role="group" aria-label="검색 범위">
            ${visibleChips.map((chip) => {
              const active = effectiveScope === chip.scope
              return html`
                <button
                  key=${chip.scope}
                  type="button"
                  className=${`ap-cmdk-scope-chip${active ? ' is-active' : ''}`}
                  aria-pressed=${active}
                  data-palette-scope=${chip.scope}
                  onMouseDown=${(event: ReactMouseEvent) => {
                    if (event.button === 0) event.preventDefault()
                  }}
                  onClick=${() => selectScopeChip(chip.scope)}
                >
                  ${resolveCopy(chip.label)}
                </button>
              `
            })}
            ${combinedLoading && html`<span className="ap-cmdk-loading" role="status">불러오는 중…</span>`}
          </div>
        `}

        ${combinedErrors.length > 0 && html`
          <div className="ap-cmdk-error-bar" role="alert" data-testid="cmdk-entity-error">
            <span className="ap-cmdk-error-text">
              읽기 실패 (${combinedErrors.map((f) => f.label).join(', ')}): ${combinedErrors[0]!.message}
            </span>
            <button
              type="button"
              className="ap-cmdk-retry"
              disabled=${combinedLoading}
              onMouseDown=${(event: ReactMouseEvent) => {
                if (event.button === 0) event.preventDefault()
              }}
              onClick=${() => {
                if (entityFailures.length > 0) retryEntityFailures()
                if (globalSearch.error !== null) globalSearch.retry()
                inputRef.current?.focus()
              }}
            >
              다시 불러오기
            </button>
          </div>
        `}

        ${hasTerm && isMember && globalSearch.degradedBuckets.length > 0 && html`
          <div className="ap-cmdk-notice-bar" role="status" data-testid="cmdk-degraded-buckets">
            <div className="ap-cmdk-notice-head">
              <span className="ap-cmdk-notice-badge">일부 결과만 표시</span>
              <div className="ap-cmdk-notice-list">
                ${globalSearch.degradedBuckets.map((item) => html`
                  <span
                    key=${item.key}
                    className="ap-cmdk-notice-chip"
                    data-degraded-scope=${item.scope}
                    data-degraded-reason=${item.reason}
                    title=${item.message}
                  >
                    ${item.scopeLabel}: ${item.reasonLabel}
                  </span>
                `)}
              </div>
            </div>
          </div>
        `}

        ${hasTerm && isMember && globalSearch.unsearchedSandboxes.length > 0 && html`
          <div
            className="ap-cmdk-notice-bar is-unsearched"
            role="status"
            data-testid="cmdk-unsearched-sandboxes"
            data-expanded=${sandboxesExpanded ? 'true' : 'false'}
          >
            <div className="ap-cmdk-notice-head">
              <span className="ap-cmdk-notice-badge">찾아보지 않음</span>
              <span className="ap-cmdk-notice-summary">
                샌드박스 ${globalSearch.unsearchedSandboxes.length}곳은 찾아보지 않았습니다
              </span>
              <button
                type="button"
                className="ap-cmdk-notice-toggle"
                data-testid="cmdk-unsearched-toggle"
                aria-expanded=${sandboxesExpanded}
                aria-controls="ap-cmdk-unsearched-list"
                onMouseDown=${(event: ReactMouseEvent) => {
                  if (event.button === 0) event.preventDefault()
                }}
                onClick=${() => {
                  setSandboxesExpanded((v) => !v)
                  inputRef.current?.focus()
                }}
              >
                ${sandboxesExpanded ? '목록 접기' : '목록 보기'}
              </button>
            </div>
            ${sandboxesExpanded && html`
              <div
                id="ap-cmdk-unsearched-list"
                className="ap-cmdk-notice-list is-scrollable"
                data-testid="cmdk-unsearched-list"
              >
                ${globalSearch.unsearchedSandboxes.map((sb) => html`
                  <span
                    key=${sb.key}
                    className="ap-cmdk-notice-chip"
                    data-unsearched-keeper=${sb.keeper}
                    data-unsearched-reason=${sb.reason}
                    title=${sb.message}
                  >
                    <span className="ap-cmdk-notice-keeper">${sb.keeper}</span>
                    <span>(${sb.backendLabel} · ${sb.reasonLabel})</span>
                  </span>
                `)}
              </div>
            `}
          </div>
        `}

        <div ref=${listRef} id="ap-cmdk-list" className="ap-cmdk-list"
          role=${flatResults.length > 0 ? 'listbox' : 'status'} aria-label=${flatResults.length > 0 ? '명령 결과' : undefined}>
          ${flatResults.length === 0
            ? html`
                <div className="ap-cmdk-empty">
                  ${!hasTerm && effectiveScope === 'files'
                    ? '파일 이름이나 코드 내용을 입력해 검색하세요.'
                    : !hasTerm && effectiveScope === 'memos'
                      ? '파일 메모(~memo) 내용이나 작성자를 입력해 검색하세요.'
                      : combinedLoading
                        ? '항목을 불러오는 중…'
                        : combinedErrors.length > 0
                          ? '일부 실시간 항목을 불러오지 못했습니다. 위에서 다시 불러오세요.'
                          : globalSearch.unsearchedSandboxes.length > 0
                            ? `검색한 범위에서는 일치하는 항목이 없습니다. 샌드박스 ${globalSearch.unsearchedSandboxes.length}곳은 찾아보지 않았습니다.`
                            : globalSearch.degradedBuckets.length > 0
                              ? '일부 범위만 검색했으며 일치하는 항목이 없습니다.'
                              : '일치하는 명령이 없습니다.'}
                </div>
              `
            : html`
                ${sections.map((section) => html`
                  <${Fragment} key=${section.id}>
                    <div className="ap-cmdk-section" role="presentation" data-palette-section=${section.id}>
                      <span className="ap-cmdk-section-title">${section.label}</span>
                      ${section.totalCount !== undefined && section.totalCount > section.matches.length && html`
                        <span className="ap-cmdk-section-count">${section.matches.length} / ${section.totalCount}</span>
                      `}
                    </div>
                    ${section.matches.map((m) => renderOption(m, shouldShowCategoryTag(section.id, section.label, m.item)))}
                  <//>
                `)}
                ${tailMatch && renderOption(tailMatch, true)}
                ${hiddenCount > 0 && html`
                  <div className="ap-cmdk-more-hint" role="note" data-testid="cmdk-more-hint">
                    +${hiddenCount}개 더 있음 — ${hasTerm ? '검색어를 더 좁혀 입력하세요' : '검색어를 입력하세요'}
                  </div>
                `}
              `}
        </div>

        ${!mobile && html`
          <footer className="ap-cmdk-foot">
            <span id="ap-cmdk-keys" className="ap-cmdk-foot-keys">
              <span className="ap-cmdk-key-hint"><kbd className="ap-kbd">↑↓</kbd> 이동</span>
              <span className="ap-cmdk-key-hint"><kbd className="ap-kbd">Enter</kbd> 실행</span>
              ${isMember && html`<span className="ap-cmdk-key-hint"><kbd className="ap-kbd">@</kbd><kbd className="ap-kbd">#</kbd><kbd className="ap-kbd">!</kbd><kbd className="ap-kbd">:file</kbd><kbd className="ap-kbd">~memo</kbd><kbd className="ap-kbd">${'>'}</kbd> 범위</span>`}
              <span className="ap-cmdk-key-hint"><kbd className="ap-kbd">Esc</kbd> 닫기</span>
            </span>
            ${hiddenCount > 0 && html`
              <span className="ap-cmdk-foot-more">+${hiddenCount}개 더 있음</span>
            `}
          </footer>
        `}
      </div>
    </div>
  `
}

export default CommandPalette
