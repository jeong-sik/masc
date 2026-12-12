/**
 * Raycast-Style Universal Command Palette (`⌘K` / `Ctrl+K`).
 *
 * Lazily loaded on first `⌘K` open so `@leeoniya/ufuzzy` and command execution
 * schemas stay out of the critical first-load JS chunk.
 *
 * Indexes:
 * - All Proposal A+ routes (`ROUTE_MANIFEST`)
 * - Explicit `Account:` commands (Operator identity & workspace access)
 * - Explicit `Provider:` commands (LLM providers, quotas, failover lanes — zero conflation!)
 * - Explicit `Setting:` keys (Schema-driven runtime config categories)
 * - Theme (`dark | light`) & Static High-Contrast (`data-contrast="high"`) toggles
 * - Direct Shell & Operator actions
 */

import { html } from '../lib/html'
import {
  type ReactElement,
  useEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { useFocusScope } from '../../design-system/headless-react/use-focus-scope'
import {
  authSession,
  bootstrapAuthSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  type AuthSession,
} from '../core/auth'
import { startObserverStream } from '../core/observer'
import { apiGet, apiMutate } from '../core/transport'
import { fetchRuntimeDefaults } from '../api/dashboard-runtime'
import {
  createCommandSearcher,
  type CommandSearchItem,
} from '../components/primitives/command-search'
import {
  ROUTE_MANIFEST,
  isRouteLockedForSession,
  navigate,
} from '../routes/router'
import { ShellIcon } from './icons'
import {
  cycleDensityPref,
  stepUiScale,
  updateUserPrefs,
  userPrefs,
  activeContrast,
  activeTheme,
  type ThemePreset,
} from '../lib/user-prefs'
import {
  closeCommandPalette,
  commandPaletteOpen,
  pushShellToast,
  recordIncident,
  refreshPendingHitl,
  toggleHighContrast,
  toggleIncidentsOverlay,
  toggleQueueContextOverlay,
  toggleRail,
  toggleThemeMode,
} from './shell-state'

export type CommandGroup = 'Route' | 'Account' | 'Provider' | 'Setting' | 'Theme' | 'Action'

export interface PaletteCommand extends CommandSearchItem {
  readonly group: CommandGroup
  readonly subtitle: string
  readonly shortcut?: string
  readonly locked?: boolean
  readonly run: () => unknown
}

import { ROUTE } from '../routes/paths'
import { isDismissEscape, isImeComposing, isUnmodifiedKeyDown } from '../lib/keyboard'

export function buildPaletteCommands(session: AuthSession): readonly PaletteCommand[] {
  const cmds: PaletteCommand[] = []

  // 1. All A+ routes (excluding Account routes duplicated under explicit Account: namespace)
  for (const entry of ROUTE_MANIFEST) {
    if (entry.workspace === 'account') continue
    const locked = isRouteLockedForSession(entry.access, session)
    cmds.push({
      id: `route:${entry.id}`,
      label: entry.label,
      category: entry.workspace,
      keywords: [...entry.keywords, entry.path],
      group: 'Route',
      subtitle: locked
        ? `${entry.path} · ${entry.access === 'admin' ? 'Admin only' : 'Restricted'}`
        : entry.path,
      locked,
      run: () => navigate(entry.path),
    })
  }

  // 2. Account: namespace (Operator Identity, Workspace Access and the person's own provider accounts)
  const adminLocked = isRouteLockedForSession('admin', session)
  const memberLocked = isRouteLockedForSession('member', session)
  const operatorDigestLocked = adminLocked
  cmds.push(
    {
      id: 'account:profile',
      label: 'Account: Profile, Sessions & Workspaces',
      category: 'Account',
      keywords: ['account', 'whoami', 'login', 'workspace', 'local-operator', '계정', '프로필'],
      group: 'Account',
      subtitle: ROUTE.accountProfile,
      run: () => navigate(ROUTE.accountProfile),
    },
    {
      id: 'account:pats',
      label: 'Account: Personal Access Tokens (PATs)',
      category: 'Account',
      keywords: ['account', 'pat', 'token', 'mcp', '토큰'],
      group: 'Account',
      subtitle: memberLocked ? `${ROUTE.accountPats} · Restricted` : ROUTE.accountPats,
      locked: memberLocked,
      run: () => navigate(ROUTE.accountPats),
    },
    {
      id: 'account:providers',
      label: 'Account: Provider Accounts (제공자 계정)',
      category: 'Account',
      keywords: ['account', 'provider', 'api key', 'oauth', 'login', 'subscription', '제공자', '구독'],
      group: 'Account',
      subtitle: memberLocked ? `${ROUTE.accountProviders} · Restricted` : ROUTE.accountProviders,
      locked: memberLocked,
      run: () => navigate(ROUTE.accountProviders),
    },
    {
      id: 'account:members',
      label: 'Account: Members & Admin Lifecycle',
      category: 'Account',
      keywords: ['account', 'member', 'admin', 'disable', 'revoke', '구성원'],
      group: 'Account',
      subtitle: adminLocked ? `${ROUTE.accountMembers} · Admin only` : ROUTE.accountMembers,
      locked: adminLocked,
      run: () => navigate(ROUTE.accountMembers),
    },
    {
      id: 'account:permission-sets',
      label: 'Account: Permission Sets',
      category: 'Account',
      keywords: ['account', 'permission', 'permission set', 'boundary', 'rbac', '권한 묶음'],
      group: 'Account',
      subtitle: adminLocked ? `${ROUTE.accountPermissionSets} · Admin only` : ROUTE.accountPermissionSets,
      locked: adminLocked,
      run: () => navigate(ROUTE.accountPermissionSets),
    },
    {
      id: 'account:invites',
      label: 'Account: Invitations',
      category: 'Account',
      keywords: ['account', 'invite', '초대'],
      group: 'Account',
      subtitle: adminLocked ? `${ROUTE.accountInvites} · Admin only` : ROUTE.accountInvites,
      locked: adminLocked,
      run: () => navigate(ROUTE.accountInvites),
    },
    {
      id: 'account:allowlist',
      label: 'Account: Sign-In Allowlist',
      category: 'Account',
      keywords: ['account', 'allowlist', 'google', 'github', '허용'],
      group: 'Account',
      subtitle: adminLocked ? `${ROUTE.accountAllowlist} · Admin only` : ROUTE.accountAllowlist,
      locked: adminLocked,
      run: () => navigate(ROUTE.accountAllowlist),
    },
    {
      id: 'account:changes',
      label: 'Account: Access Changes (활동 기록)',
      category: 'Account',
      keywords: ['account', 'changes', 'activity', 'audit', 'log', '활동 기록', '변경'],
      group: 'Account',
      subtitle: adminLocked ? `${ROUTE.accountChanges} · Admin only` : ROUTE.accountChanges,
      locked: adminLocked,
      run: () => navigate(ROUTE.accountChanges),
    },
    {
      id: 'account:reload-session',
      label: 'Account: Refresh Auth Session',
      category: 'Account',
      keywords: ['account', 'session', 'refresh', 'csrf', '재조회'],
      group: 'Account',
      subtitle: 'Re-read /health & session state',
      run: async () => {
        await bootstrapAuthSession()
        void startObserverStream()
        pushShellToast('세션 상태를 다시 확인했습니다.', 'info')
      },
    },
  )

  if (session.kind === 'signed_in') {
    cmds.push({
      id: 'account:sign-out',
      label: 'Account: Sign Out',
      category: 'Account',
      keywords: ['account', 'logout', 'signout', '로그아웃'],
      group: 'Account',
      subtitle: 'POST /auth/logout',
      run: async () => {
        const res = await apiMutate('POST', '/auth/logout')
        if (!res.ok && res.error.kind !== 'unauthorized') {
          pushShellToast(`로그아웃 실패: ${res.error.message}`, 'error')
          return
        }
        await bootstrapAuthSession()
        navigate(ROUTE.account)
        pushShellToast('로그아웃되었습니다.', 'info')
      },
    })
  }

  // 3. Provider: namespace (usage, limits and spend of the providers; keys live under Account and Settings)
  cmds.push(
    {
      id: 'provider:quotas',
      label: 'Provider: Quotas & Rate Limits',
      category: 'Provider',
      keywords: ['provider', 'quota', 'codex', 'claude', 'antigravity', 'glm', 'kimi', '429', '할당량'],
      group: 'Provider',
      subtitle: memberLocked ? `${ROUTE.runtimeQuotas} · Restricted` : `${ROUTE.runtimeQuotas} — Provider usage, limits and paused accounts`,
      locked: memberLocked,
      run: () => navigate(ROUTE.runtimeQuotas),
    },
    {
      id: 'provider:efficiency',
      label: 'Provider: Prompt Cache & Spend Efficiency',
      category: 'Provider',
      keywords: ['provider', 'cache', 'spend', 'cost', 'token', '캐시'],
      group: 'Provider',
      subtitle: memberLocked ? `${ROUTE.runtimeEfficiency} · Restricted` : ROUTE.runtimeEfficiency,
      locked: memberLocked,
      run: () => navigate(ROUTE.runtimeEfficiency),
    },
    {
      id: 'provider:lanes',
      label: 'Provider: Failover Lanes & Exact Output',
      category: 'Provider',
      keywords: ['provider', 'lane', 'failover', 'exact', 'fusion', 'model', '레인'],
      group: 'Provider',
      subtitle: memberLocked ? `${ROUTE.runtimeLanes} · Restricted` : ROUTE.runtimeLanes,
      locked: memberLocked,
      run: () => navigate(ROUTE.runtimeLanes),
    },
  )

  // 4. Setting: namespace (Schema-Driven Config Keys)
  cmds.push(
    {
      id: 'setting:runtime',
      label: 'Setting: runtime.toml Schema & Diff',
      category: 'Setting',
      keywords: ['setting', 'config', 'runtime', 'toml', '설정'],
      group: 'Setting',
      subtitle: adminLocked ? `${ROUTE.settings} · Admin only` : ROUTE.settings,
      locked: adminLocked,
      run: () => navigate(ROUTE.settings),
    },
    {
      id: 'setting:candle-halflife',
      label: 'Setting: candle.half_life_hours & Pricing Mode',
      category: 'Setting',
      keywords: ['setting', 'candle', 'half_life', 'pricing', '캔들'],
      group: 'Setting',
      subtitle: adminLocked ? `${ROUTE.settings}?section=candle · Admin only` : `${ROUTE.settings}?section=candle`,
      locked: adminLocked,
      run: () => navigate(`${ROUTE.settings}?section=candle`),
    },
    {
      id: 'setting:sandbox-policy',
      label: 'Setting: sandbox.microvm & Execution Policy',
      category: 'Setting',
      keywords: ['setting', 'sandbox', 'microvm', 'docker', 'ssh', '보안'],
      group: 'Setting',
      subtitle: adminLocked ? `${ROUTE.settings}?section=sandbox · Admin only` : `${ROUTE.settings}?section=sandbox`,
      locked: adminLocked,
      run: () => navigate(`${ROUTE.settings}?section=sandbox`),
    },
    {
      id: 'setting:keeper-defaults',
      label: 'Setting: keeper.default_lane & Compaction',
      category: 'Setting',
      keywords: ['setting', 'keeper', 'lane', 'compaction', '키퍼'],
      group: 'Setting',
      subtitle: adminLocked ? `${ROUTE.settings}?section=keeper · Admin only` : `${ROUTE.settings}?section=keeper`,
      locked: adminLocked,
      run: () => navigate(`${ROUTE.settings}?section=keeper`),
    },
  )

  // 5. Theme and personal preferences
  const currentTheme = activeTheme.peek()
  const currentContrast = activeContrast.peek()
  const currentPrefs = userPrefs.peek()
  const applyPresetFromPalette = (preset: ThemePreset, label: string) => {
    updateUserPrefs({ theme: preset })
    pushShellToast(`테마 변경: ${label}`, 'info')
  }

  cmds.push(
    {
      id: 'theme:toggle',
      label: currentTheme === 'dark'
        ? 'Theme: Switch to Warm Archival Paper (Light)'
        : 'Theme: Switch to Tempered Slate (Dark)',
      category: 'Theme',
      keywords: ['theme', 'dark', 'light', 'paper', 'slate', '테마', '라이트', '다크'],
      group: 'Theme',
      subtitle: `Current: ${currentTheme}`,
      run: () => {
        const next = toggleThemeMode()
        pushShellToast(`테마 변경: ${next === 'light' ? 'Warm Archival Paper (Light)' : 'Tempered Slate (Dark)'}`, 'info')
      },
    },
    {
      id: 'theme:preset-system',
      label: 'Theme: System Auto (OS Color Scheme)',
      category: 'Theme',
      keywords: ['theme', 'system', 'auto', 'os', '테마', '시스템'],
      group: 'Theme',
      subtitle: currentPrefs.theme === 'system' ? 'Active' : 'Follow OS light/dark preference',
      run: () => applyPresetFromPalette('system', 'System Auto'),
    },
    {
      id: 'theme:preset-dark',
      label: 'Theme: Dark · Tempered Slate',
      category: 'Theme',
      keywords: ['theme', 'dark', 'slate', 'default', '다크'],
      group: 'Theme',
      subtitle: currentPrefs.theme === 'dark' ? 'Active' : 'Default OKLCH dark palette',
      run: () => applyPresetFromPalette('dark', 'Dark · Tempered Slate'),
    },
    {
      id: 'theme:preset-midnight',
      label: 'Theme: Midnight · OLED',
      category: 'Theme',
      keywords: ['theme', 'midnight', 'oled', 'black', '미드나잇'],
      group: 'Theme',
      subtitle: currentPrefs.theme === 'midnight' ? 'Active' : 'Deep OLED black palette',
      run: () => applyPresetFromPalette('midnight', 'Midnight · OLED'),
    },
    {
      id: 'theme:preset-ash',
      label: 'Theme: Ash · Cool Slate',
      category: 'Theme',
      keywords: ['theme', 'ash', 'cool', 'slate', '애쉬'],
      group: 'Theme',
      subtitle: currentPrefs.theme === 'ash' ? 'Active' : 'Soft cool slate palette',
      run: () => applyPresetFromPalette('ash', 'Ash · Cool Slate'),
    },
    {
      id: 'theme:preset-light',
      label: 'Theme: Light · Warm Paper',
      category: 'Theme',
      keywords: ['theme', 'light', 'paper', 'archival', '라이트'],
      group: 'Theme',
      subtitle: currentPrefs.theme === 'light' ? 'Active' : 'Warm Archival Paper',
      run: () => applyPresetFromPalette('light', 'Light · Warm Paper'),
    },
    {
      id: 'theme:preset-paper-sepia',
      label: 'Theme: Paper · Sepia Parchment',
      category: 'Theme',
      keywords: ['theme', 'sepia', 'parchment', 'warm', '세피아'],
      group: 'Theme',
      subtitle: currentPrefs.theme === 'paper-sepia' ? 'Active' : 'Warm sepia parchment',
      run: () => applyPresetFromPalette('paper-sepia', 'Paper · Sepia'),
    },
    {
      id: 'theme:high-contrast',
      label: currentContrast === 'high'
        ? 'Theme: Disable High-Contrast Mode'
        : 'Theme: Enable High-Contrast Mode (APCA Lc ≥ 90)',
      category: 'Theme',
      keywords: ['contrast', 'hc', 'high contrast', 'accessibility', 'a11y', '고대비'],
      group: 'Theme',
      subtitle: `data-contrast="${currentContrast === 'high' ? 'high' : 'normal'}"`,
      run: () => {
        const next = toggleHighContrast()
        pushShellToast(`고대비 모드: ${next === 'high' ? '켜짐 (Lc ≥ 90)' : '기본'}`, 'info')
      },
    },
    {
      id: 'theme:cycle-density',
      label: `Theme: Cycle UI Density (${currentPrefs.density})`,
      category: 'Theme',
      keywords: ['density', 'compact', 'normal', 'comfortable', 'spacing', '밀도'],
      group: 'Theme',
      subtitle: 'compact → normal → comfortable',
      run: () => {
        const next = cycleDensityPref()
        pushShellToast(`UI 밀도 변경: ${next}`, 'info')
      },
    },
    {
      id: 'theme:zoom-in',
      label: `Theme: Zoom UI Scale In (${Math.round(currentPrefs.uiScale * 100)}%)`,
      category: 'Theme',
      keywords: ['zoom', 'scale', 'font', 'bigger', '확대', '글꼴'],
      group: 'Theme',
      subtitle: '+5% UI scale (max 135%)',
      run: () => {
        const next = stepUiScale(0.05)
        pushShellToast(`UI 배율: ${Math.round(next * 100)}%`, 'info')
      },
    },
    {
      id: 'theme:zoom-out',
      label: `Theme: Zoom UI Scale Out (${Math.round(currentPrefs.uiScale * 100)}%)`,
      category: 'Theme',
      keywords: ['zoom', 'scale', 'font', 'smaller', '축소', '글꼴'],
      group: 'Theme',
      subtitle: '-5% UI scale (min 85%)',
      run: () => {
        const next = stepUiScale(-0.05)
        pushShellToast(`UI 배율: ${Math.round(next * 100)}%`, 'info')
      },
    },
    {
      id: 'theme:zoom-reset',
      label: 'Theme: Reset UI Scale to 100%',
      category: 'Theme',
      keywords: ['zoom', 'scale', 'reset', '100%', '초기화'],
      group: 'Theme',
      subtitle: `Current: ${Math.round(currentPrefs.uiScale * 100)}%`,
      run: () => {
        updateUserPrefs({ uiScale: 1 })
        pushShellToast('UI 배율: 100%', 'info')
      },
    },
    {
      id: 'setting:appearance-microphone-prefs',
      label: 'Setting: Open Appearance & Microphone Preferences',
      category: 'Setting',
      keywords: ['appearance', 'microphone', 'theme', 'font', 'density', '화면', '마이크', '설정'],
      group: 'Setting',
      subtitle: `${ROUTE.accountProfile} — Available to all roles`,
      run: () => navigate(ROUTE.accountProfile),
    },
  )

  // 6. Direct Actions
  cmds.push(
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:queue-context',
          label: 'Action: Toggle Queue & Context Quick-Peek',
          category: 'Action',
          keywords: ['queue', 'context', 'ctx', 'peek', '큐', '컨텍스트'],
          group: 'Action' as const,
          subtitle: 'Read-only live queue & context overview',
          shortcut: '⌘T',
          run: () => {
            if (!canAccessMemberWorkspace(authSession.peek())) return
            toggleQueueContextOverlay()
          },
        }]
      : []),
    {
      id: 'action:incidents',
      label: 'Action: Toggle Historical Incidents (Ch3)',
      category: 'Action',
      keywords: ['incident', 'error', 'alert', 'ch3', '장애', '이력'],
      group: 'Action',
      subtitle: 'Read-only Channel 3 historical incidents',
      shortcut: 'I',
      run: () => toggleIncidentsOverlay(),
    },
    {
      id: 'action:toggle-rail',
      label: 'Action: Toggle Navigation Rail',
      category: 'Action',
      keywords: ['sidebar', 'rail', 'collapse', 'expand', '사이드바'],
      group: 'Action',
      subtitle: '208px expanded ↔ 56px collapsed',
      shortcut: 'B',
      run: () => toggleRail(),
    },
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:refresh-hitl',
          label: 'Action: Refresh Pending Approvals & Asks',
          category: 'Action',
          keywords: ['refresh', 'approval', 'ask', 'inbox', '승인', '새로고침'],
          group: 'Action' as const,
          subtitle: 'Fetch Query.keeperToolApprovals & /api/v1/keepers/asks',
          run: async () => {
            if (!canAccessMemberWorkspace(authSession.peek())) {
              pushShellToast('로그인된 멤버 세션에서만 승인 대기열을 새로고침할 수 있습니다.', 'info')
              return
            }
            await refreshPendingHitl()
            pushShellToast('승인 및 질문 대기열을 새로고침했습니다.', 'info')
          },
        }]
      : []),
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:reconnect-observer',
          label: 'Action: Reconnect Observer SSE Stream',
          category: 'Action',
          keywords: ['sse', 'observer', 'reconnect', 'live', '재연결'],
          group: 'Action' as const,
          subtitle: 'Restart shared observer stream',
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
      label: 'Action: Read Operator Digest Snapshot',
      category: 'Action',
      keywords: ['operator', 'digest', 'probe', 'health', '운영자'],
      group: 'Action',
      subtitle: operatorDigestLocked
        ? 'GET /api/v1/operator/digest · Admin only'
        : 'GET /api/v1/operator/digest (read-only)',
      locked: operatorDigestLocked,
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
        pushShellToast(`Operator digest: ${status}`, 'success')
      },
    },
    ...(canAccessMemberWorkspace(session)
      ? [{
          id: 'action:runtime-defaults-check',
          label: 'Action: Inspect Resolved Runtime Defaults',
          category: 'Action',
          keywords: ['runtime', 'defaults', 'model', 'routing', '런타임'],
          group: 'Action' as const,
          subtitle: 'GraphQL Query.runtimeDefaults (read-only)',
          run: async () => {
            if (!canAccessMemberWorkspace(authSession.peek())) {
              pushShellToast('로그인된 세션에서만 런타임 기본값을 조회할 수 있습니다.', 'info')
              return
            }
            try {
              const parsed = await fetchRuntimeDefaults()
              pushShellToast(
                `Default runtime: ${parsed.default_runtime_id ?? '없음'} (${parsed.runtimes.length} configured)`,
                'success',
              )
            } catch (cause) {
              pushShellToast(
                `런타임 기본값 조회 실패: ${cause instanceof Error ? cause.message : String(cause)}`,
                'warning',
              )
            }
          },
        }]
      : []),
  )

  return cmds
}

function renderHighlightedLabel(label: string, ranges: readonly [number, number][]): ReactElement {
  if (ranges.length === 0) return html`<span>${label}</span>`
  const parts: (string | ReactElement)[] = []
  let cursor = 0
  for (const [start, end] of ranges) {
    if (start > cursor) parts.push(label.slice(cursor, start))
    if (end > start) {
      parts.push(html`<mark key=${start} className="ap-cmdk-mark">${label.slice(start, end)}</mark>`)
      cursor = end
    }
  }
  if (cursor < label.length) parts.push(label.slice(cursor))
  return html`<span>${parts}</span>`
}

export function CommandPalette(): ReactElement | null {
  const open = commandPaletteOpen.value
  const session = authSession.value
  const [query, setQuery] = useState('')
  const [selectedIdx, setSelectedIdx] = useState(0)
  const dialogRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLDivElement>(null)

  useFocusScope({
    containerRef: dialogRef,
    active: open,
    initialFocus: () => inputRef.current,
  })

  const commands = useMemo(
    () => buildPaletteCommands(session),
    // Recompute on any AuthSession change or theme/contrast/userPrefs changes.
    [session, activeTheme.value, activeContrast.value, userPrefs.value],
  )
  const searcher = useMemo(() => createCommandSearcher(commands), [commands])
  const results = useMemo(() => searcher.search(query, 30), [searcher, query])

  useEffect(() => {
    setSelectedIdx(0)
  }, [query, open])

  useEffect(() => {
    if (!open) return
    setQuery('')
    setSelectedIdx(0)
    queueMicrotask(() => inputRef.current?.focus())
  }, [open])

  // Enter can close the palette on keydown. The next repeat then targets
  // the restored button, so keep ownership of that key through keyup.
  useEffect(() => {
    let heldEnter = false
    const release = () => { heldEnter = false }
    const onKeyUp = (event: KeyboardEvent) => {
      if (event.key === 'Enter') release()
    }
    const onWindowKeyDown = (event: KeyboardEvent) => {
      const dialog = dialogRef.current
      if (event.key === 'Enter') {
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
      } else if (dialog && isDismissEscape(event)) {
        event.preventDefault()
        event.stopPropagation()
        closeCommandPalette()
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

  useEffect(() => {
    if (!open) return
    const selectedEl = listRef.current?.querySelector('.ap-cmdk-item.is-selected') as HTMLElement | null
    selectedEl?.scrollIntoView?.({ block: 'nearest' })
  }, [selectedIdx, open, query])

  if (!open) return null

  const execute = (cmd: PaletteCommand | undefined) => {
    if (!cmd) return
    closeCommandPalette()
    void cmd.run()
  }

  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (!isUnmodifiedKeyDown(event)) return
    if (event.key === 'ArrowDown') {
      event.preventDefault()
      setSelectedIdx((i) => (results.length === 0 ? 0 : (i + 1) % results.length))
      return
    }
    if (event.key === 'ArrowUp') {
      event.preventDefault()
      setSelectedIdx((i) => (results.length === 0 ? 0 : (i - 1 + results.length) % results.length))
      return
    }
    if (event.key === 'Enter') {
      event.preventDefault()
      if (!event.repeat) execute(results[selectedIdx]?.item)
    }
  }

  return html`
    <div
      className="cmdk-backdrop"
      role="presentation"
      data-testid="command-palette-backdrop"
      onClick=${(event: ReactMouseEvent) => {
        if (event.target === event.currentTarget) closeCommandPalette()
      }}
    >
      <div
        ref=${dialogRef}
        className="ap-cmdk-dialog"
        role="dialog"
        aria-modal="true"
        aria-label="명령 팔레트"
      >
        <div className="ap-cmdk-input-row">
          <${ShellIcon} name="search" size=${16} className="ap-muted" />
          <input
            ref=${inputRef}
            type="text"
            className="ap-cmdk-input"
            role="combobox"
            aria-label="명령 검색"
            aria-describedby="ap-cmdk-keys"
            aria-expanded=${results.length > 0}
            aria-controls=${results.length > 0 ? 'ap-cmdk-list' : undefined}
            aria-activedescendant=${results[selectedIdx] ? `ap-cmdk-opt-${selectedIdx}` : undefined}
            aria-autocomplete="list"
            placeholder="화면, 계정, 설정 검색…"
            value=${query}
            onKeyDown=${onKeyDown}
            onInput=${(event: SyntheticEvent) => setQuery((event.currentTarget as HTMLInputElement).value)}
          />
          <button type="button" className="ap-cmdk-close" aria-label="명령 팔레트 닫기 (Esc)" onClick=${closeCommandPalette}>
            <kbd className="ap-kbd">Esc</kbd>
          </button>
        </div>

        <div ref=${listRef} id="ap-cmdk-list" className="ap-cmdk-list"
          role=${results.length > 0 ? 'listbox' : 'status'} aria-label=${results.length > 0 ? '명령 결과' : undefined}>
          ${results.length === 0
            ? html`<div className="ap-cmdk-empty">일치하는 명령이 없습니다.</div>`
            : results.map((match, idx) => {
                const { item, labelRanges } = match
                const selected = idx === selectedIdx
                return html`
                  <button
                    key=${item.id}
                    id=${`ap-cmdk-opt-${idx}`}
                    type="button"
                    role="option"
                    tabIndex=${-1}
                    aria-selected=${selected ? 'true' : 'false'}
                    className=${`ap-cmdk-item${selected ? ' is-selected' : ''}${item.locked ? ' is-locked' : ''}`}
                    data-command-id=${item.id}
                    onMouseDown=${(event: ReactMouseEvent) => {
                      if (event.button === 0) event.preventDefault()
                    }}
                    onMouseMove=${() => setSelectedIdx(idx)}
                    onClick=${() => execute(item)}
                  >
                    <div className="ap-cmdk-item-main">
                      <span className="ap-cmdk-group">${item.group}</span>
                      <span className="ap-cmdk-label">
                        ${renderHighlightedLabel(item.label, labelRanges)}
                      </span>
                      ${item.locked && html`<${ShellIcon} name="lock" size=${12} />`}
                    </div>
                    <div className="ap-cmdk-item-meta">
                      <span className="ap-cmdk-sub mono">${item.subtitle}</span>
                      ${item.shortcut && html`<kbd className="ap-kbd">${item.shortcut}</kbd>`}
                    </div>
                  </button>
                `
              })}
        </div>

        <footer className="ap-cmdk-foot">
          <span id="ap-cmdk-keys">↑↓ 이동 · Enter 실행 · Esc 닫기</span>
          <span className="mono">Account: · Provider: · Setting:</span>
        </footer>
      </div>
    </div>
  `
}

export default CommandPalette
