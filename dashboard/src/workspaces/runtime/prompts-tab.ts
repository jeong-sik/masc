/**
 * Settings: shared prompts
 *
 * - Lists the prompt catalog (`Query.prompts` via Relay GraphQL) by what each
 *   prompt is for (`prompt-names.ts`). The prompts an operator writes whole
 *   (`primary`) are shown; the pieces the server fills into a larger text
 *   (`fragment`) join the list behind a switch. The Keeper world's
 *   value system (`keeper.worldview`) is one of the primary prompts, and the
 *   per-turn world frame is the `keeper.world.*` fragments.
 * - An override replaces the file text of one key (`POST /api/v1/prompts`
 *   `set`); clearing it puts the file text back (`clear`). Both are admin
 *   tools on the server, so the editor is shown only to an admin session.
 * - Overrides the server saved but does not apply (`held_back`) are listed
 *   with the server's reason above the list. Clearing one removes it from
 *   disk; the server's clear takes held-back entries too.
 * - A failed answer is read by `failureOutcome`. Transport decodes only a 2xx
 *   answer, so one that fails to decode is a change the server made: the
 *   operator is told the answer was unreadable, not that the change failed.
 *   With no answer, or a 5xx, the outcome is unknown and the operator is told
 *   so. Either way the catalog is read again; a refusal changed nothing.
 * - A write ends when the catalog read after it does, so the detail never
 *   shows the text a save just replaced. A later write's read replaces an
 *   earlier one in the cache; the earlier write then waits for the later
 *   read. What the operator is told says whether that read succeeded.
 * - Drafts and requests live in `prompt-edits.ts`, so they outlast the detail
 *   and the tab. A refusal or an unknown outcome is always told in a toast.
 * - The second view lists prompt presets (`presets-panel.ts`), which snapshot
 *   the overrides together with keeper instructions and runtime routing. It
 *   reads the same catalog to compare a preset's overrides with the text in
 *   force.
 */

import { html } from '../../lib/html'
import { currentUiLang } from '../../lib/copy'
import { isDismissEscape } from '../../lib/keyboard'
import { listNavDelta as sharedListNavDelta } from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { useEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactNode, type SyntheticEvent } from 'react'

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'home' | 'end' | 'enter' | null {
  return sharedListNavDelta(event, { homeEnd: 'always', acceptLowercaseJK: false })
}
import { graphql } from 'relay-runtime'
import type {
  PromptsTabCatalogQuery,
  PromptsTabCatalogQuery$data,
} from '../../__generated__/PromptsTabCatalogQuery.graphql'
import { apiMutate, authSession, canAccessAdmin, canAccessMemberWorkspace, resourceCache, sessionEpoch, type ApiError, type Observed } from '../../core'
import { useUnnamedReads } from '../../core/followed-reads'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import { MasterDetail } from '../../components/primitives/master-detail'
import { ConfirmButton, RefreshButton } from '../../components/primitives'
import { SettingsLink } from '../settings/settings-link'
import { pushShellToast } from '../../shell/shell-state'
import { Chip, SourceChip } from './prompt-chip'
import { PromptDetail } from './prompt-detail'
import {
  beginPromptWrite,
  finishPromptWrite,
  promptEditsFor,
  appliedToast,
  setPromptDraft,
  writeEndText,
  type PromptWriteEnd,
} from './prompt-edits'
import { PresetsPanel } from './presets-panel'
import { PresetFeedback } from './preset-writes'
import { groupPrompts, namedPrompt, promptName, type NamedPrompt } from './prompt-names'
import { fieldStyle } from './prompt-styles'
import './prompts.css'
import {
  decodeOverrideApplied,
  type OverrideApplied,
  type PromptCatalog,
  type PromptEntry,
  type PromptOverrideRequest,
  type PromptSource,
} from './prompts-wire'
import { failureOutcome } from './write-outcome'
import { decodeFailed } from '../../core/transport'

export const PROMPT_CATALOG_CACHE_KEY = 'runtime:prompts'

type FetchReason = 'mount' | 'manual'

type Section = 'prompts' | 'presets'

const SECTIONS: readonly (readonly [Section, string])[] = [
  ['prompts', '프롬프트'],
  ['presets', '프리셋 (저장해 둔 구성)'],
]

const promptsTabCatalogQuery = graphql`
  query PromptsTabCatalogQuery {
    prompts {
      prompts {
        key
        overrideDefaultMoved
        category
        operatorSurface
        authoringIssues {
          code
          field
          value
          sourceFile
        }
        description
        effective
        fileValue
        overrideValue
        filePath
        fileExists
        source
        hasOverride
        charCount
        requiredFile
        templateVariables
      }
      heldBack {
        key
        bytes
        reason
      }
    }
  }
`

function promptCatalogDecodeError(detail: string): ApiError {
  return decodeFailed(`프롬프트 목록 응답이 올바르지 않습니다: ${detail}`, 'invalid_prompt_catalog')
}

function mapPromptOperatorSurface(
  raw: PromptsTabCatalogQuery$data['prompts']['prompts'][number]['operatorSurface'],
): PromptEntry['operator_surface'] | null {
  switch (raw) {
    case 'PRIMARY':
      return 'primary'
    case 'FRAGMENT':
      return 'fragment'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapPromptSource(
  raw: PromptsTabCatalogQuery$data['prompts']['prompts'][number]['source'],
): PromptSource | null {
  switch (raw) {
    case 'OVERRIDE':
      return 'override'
    case 'FILE':
      return 'file'
    case 'MISSING':
      return 'missing'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapPromptCatalogData(
  data: PromptsTabCatalogQuery$data['prompts'] | null | undefined,
): Result<PromptCatalog, ApiError> {
  if (!data || !Array.isArray(data.prompts) || !Array.isArray(data.heldBack)) {
    return err(promptCatalogDecodeError('prompts 또는 heldBack 배열이 누락되었습니다.'))
  }
  const prompts: PromptEntry[] = []
  for (const item of data.prompts) {
    const operator_surface = mapPromptOperatorSurface(item.operatorSurface)
    if (operator_surface === null) {
      return err(promptCatalogDecodeError(`알 수 없는 operatorSurface: ${String(item.operatorSurface)}`))
    }
    const source = mapPromptSource(item.source)
    if (source === null) {
      return err(promptCatalogDecodeError(`알 수 없는 source: ${String(item.source)}`))
    }
    const authoring_issues: PromptEntry['authoring_issues'][number][] = []
    for (const issue of item.authoringIssues) {
      if (issue.code !== 'INVALID_OPERATOR_SURFACE') {
        return err(promptCatalogDecodeError(`알 수 없는 authoring issue code: ${String(issue.code)}`))
      }
      if (issue.field !== 'operator_surface') {
        return err(promptCatalogDecodeError(`알 수 없는 authoring issue field: ${issue.field}`))
      }
      authoring_issues.push({
        code: 'invalid_operator_surface',
        field: issue.field,
        value: issue.value,
        source_file: issue.sourceFile,
      })
    }
    prompts.push({
      key: item.key,
      category: item.category,
      description: item.description,
      operator_surface,
      source,
      effective: item.effective,
      file_value: item.fileValue ?? null,
      override_value: item.overrideValue ?? null,
      file_path: item.filePath ?? null,
      override_default_moved: item.overrideDefaultMoved,
      required_file: item.requiredFile,
      char_count: item.charCount,
      template_variables: [...item.templateVariables],
      authoring_issues,
    })
  }
  const held_back = data.heldBack.map((entry) => ({
    key: entry.key,
    bytes: entry.bytes,
    reason: entry.reason,
  }))
  return ok({ prompts, held_back })
}

function loadPromptCatalog(reason: FetchReason) {
  return resourceCache.fetch<PromptCatalog>(
    PROMPT_CATALOG_CACHE_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<PromptsTabCatalogQuery>(promptsTabCatalogQuery, {}, { signal })
      if (!res.ok) return res
      return mapPromptCatalogData(res.value.prompts)
    },
    { ttlMs: 30_000, topics: ['prompts'], reason },
  )
}

function matchesSearch({ entry, name, about }: NamedPrompt, group: string, needle: string): boolean {
  return `${entry.key}\n${entry.description}\n${name ?? ''}\n${about}\n${group}`.toLowerCase().includes(needle)
}

function needsPromptAttention(entry: PromptEntry, drafts: ReadonlyMap<string, string>): boolean {
  return entry.authoring_issues.length > 0
    || entry.override_default_moved
    || entry.source === 'missing'
    || drafts.has(entry.key)
}


/** `title` is the heading of the settings page; the choice of view sits beside it. */
export function PromptsTab({ title }: { readonly title: ReactNode }) {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canReadPrompts = canAccessMemberWorkspace(session)
  const canEdit = canAccessAdmin(session)
  const catalogObs = resourceCache.observe<PromptCatalog>(PROMPT_CATALOG_CACHE_KEY).value
  const [search, setSearch] = useState('')
  const [withFragments, setWithFragments] = useState(false)
  const [onlyOverrides, setOnlyOverrides] = useState(false)
  const [onlyAttention, setOnlyAttention] = useState(false)
  const [pickedKey, setPickedKey] = useState<string | null>(null)
  const [kbdCursorIndex, setKbdCursorIndex] = useState<number | null>(null)
  const kbdCursorRef = useRef<number | null>(null)
  kbdCursorRef.current = kbdCursorIndex
  const rowsRef = useRef<readonly PromptEntry[]>([])
  const rootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(rootRef)
  const listRef = useRef<HTMLDivElement>(null)
  const { drafts, writes } = promptEditsFor(epoch)
  const [section, setSection] = useState<Section>('prompts')

  useEffect(() => {
    if (!canReadPrompts) return
    void loadPromptCatalog('mount')
  }, [epoch, canReadPrompts])
  useUnnamedReads(() => { if (canReadPrompts) void loadPromptCatalog('mount') })

  const catalog = catalogObs.kind === 'value' ? catalogObs.data : null
  const attentionCount = useMemo(
    () => (catalog === null ? 0 : catalog.prompts.filter(p => needsPromptAttention(p, drafts)).length),
    [catalog, drafts],
  )
  const lang = currentUiLang()
  const groups = useMemo(() => {
    if (catalog === null) return []
    const needle = search.trim().toLowerCase()
    const listed = catalog.prompts.filter(p =>
      (onlyAttention || withFragments || p.operator_surface === 'primary')
      && (!onlyAttention || needsPromptAttention(p, drafts))
      && (!onlyOverrides || p.source === 'override'))
    return groupPrompts(listed, lang)
      .map(group => ({ ...group, prompts: group.prompts.filter(p => matchesSearch(p, group.title, needle)) }))
      .filter(group => group.prompts.length > 0)
  }, [catalog, search, withFragments, onlyOverrides, onlyAttention, drafts, lang])
  const rows = useMemo(() => groups.flatMap(group => group.prompts.map(({ entry }) => entry)), [groups])
  // The first prompt is open before anyone picks one, so the page shows its editor.
  const selectedKey = pickedKey ?? rows[0]?.key ?? null
  const selectedKeyRef = useRef<string | null>(selectedKey)
  selectedKeyRef.current = selectedKey
  const selected = catalog?.prompts.find(p => p.key === selectedKey) ?? null
  rowsRef.current = rows

  useEffect(() => {
    if (!canReadPrompts || section !== 'prompts') return
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null) return
      const items = rowsRef.current
      if (items.length === 0) return
      const rowBtns = Array.from(listRef.current?.querySelectorAll<HTMLButtonElement>('[role="listitem"] button') ?? [])
      const activeIdx = document.activeElement instanceof HTMLButtonElement
        ? rowBtns.indexOf(document.activeElement)
        : -1
      const selectedIdx = items.findIndex((p) => p.key === selectedKeyRef.current)
      const currentIdx = activeIdx >= 0
        ? activeIdx
        : kbdCursorRef.current !== null && kbdCursorRef.current >= 0 && kbdCursorRef.current < items.length
          ? kbdCursorRef.current
          : selectedIdx
      if (action === 'enter') {
        const targetIdx = currentIdx >= 0 ? currentIdx : 0
        const entry = items[targetIdx]
        if (!entry) return
        event.preventDefault()
        setKbdCursorIndex(targetIdx)
        setPickedKey(entry.key)
        return
      }
      const nextIdx = action === 'home'
        ? 0
        : action === 'end'
          ? items.length - 1
          : currentIdx < 0
            ? 0
            : Math.max(0, Math.min(items.length - 1, currentIdx + action))
      event.preventDefault()
      setKbdCursorIndex(nextIdx)
      const rowBtn = rowBtns[nextIdx]
      if (rowBtn) {
        rowBtn.scrollIntoView?.({ block: 'nearest' })
        rowBtn.focus()
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [canReadPrompts, section])

  // An edited prompt stays open while a search or a filter changes the list.
  const setDraft = (key: string, text: string | undefined) => {
    setPickedKey(key)
    setPromptDraft(epoch, key, text)
  }

  const reread = async (): Promise<Observed<PromptCatalog>> => {
    resourceCache.invalidateTopic('prompts')
    const read = await loadPromptCatalog('manual')
    // A read that a later one replaced answers with the cached value at once;
    // `mount` joins the later read instead of starting another.
    return read.kind === 'value' && read.stale ? loadPromptCatalog('mount') : read
  }

  /** Resolves to `true` once the server applied the request and the catalog read after it ended. */
  const send = async (request: PromptOverrideRequest): Promise<boolean> => {
    if (!canAccessAdmin(authSession.peek())) return false
    const { key } = request
    if (!beginPromptWrite(epoch, key)) return false
    const res = await apiMutate<OverrideApplied>('POST', '/api/v1/prompts', request, { decode: decodeOverrideApplied })
    if (epoch !== sessionEpoch.peek()) return false
    const failure = res.ok ? null : failureOutcome(res.error.kind)
    // A refusal changed nothing; any other answer may have changed the text.
    const read = failure === 'refused' ? null : await reread()
    if (epoch !== sessionEpoch.peek()) return false
    const readNote = read === null ? '' : read.kind === 'value' ? ' 목록을 다시 읽었습니다.' : ' 목록도 다시 읽지 못했습니다.'
    if (res.ok) {
      finishPromptWrite(epoch, key, undefined, request.action === 'set')
      pushShellToast(`${appliedToast(request, res.value)}${read?.kind === 'value' ? '' : `.${readNote}`}`, 'success')
      return true
    }
    const end: PromptWriteEnd | undefined = (() => {
      switch (failureOutcome(res.error.kind)) {
        case 'applied':
          return undefined
        case 'refused':
          return { kind: 'refused', action: request.action, why: res.error.message }
        case 'unknown':
          return { kind: 'unknown', why: res.error.message }
      }
    })()
    finishPromptWrite(epoch, key, end, end === undefined && request.action === 'set')
    if (end === undefined) {
      pushShellToast(`${promptName(key)}: 서버가 요청을 받았지만 답을 읽지 못했습니다 (${res.error.message}).${readNote}`, 'warning')
      return true
    }
    pushShellToast(`${promptName(key)}: ${writeEndText(end)}${readNote}`, end.kind === 'refused' ? 'error' : 'warning')
    return false
  }

  const master = html`
    <div className="pr-pane pr-pane--list">
      <div style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center' }}>
        <input
          type="search"
          data-shortcut-search="true"
          aria-label="프롬프트 찾기"
          placeholder="프롬프트 찾기…"
          value=${search}
          onInput=${(e: SyntheticEvent) => setSearch((e.currentTarget as HTMLInputElement).value)}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
            if (!isDismissEscape(e)) return
            e.preventDefault()
            e.stopPropagation()
            if (search !== '') {
              setSearch('')
            } else {
              e.currentTarget.blur()
            }
          }}
          style=${{ ...fieldStyle, flex: '1 1 0%', minWidth: 0 }}
        />
        <${RefreshButton} onRefresh=${() => loadPromptCatalog('manual')} />
      </div>
      <div className="pr-filters">
        <label className="ap-touch-label"><input type="checkbox" checked=${withFragments} onChange=${() => setWithFragments(v => !v)} /> 다른 글에 들어가는 조각도 보기</label>
        <label className="ap-touch-label"><input type="checkbox" checked=${onlyOverrides} onChange=${() => setOnlyOverrides(v => !v)} /> 고친 것만</label>
        ${(attentionCount > 0 || onlyAttention) && html`
          <button
            type="button"
            className="btn-ghost btn-compact"
            data-testid="prompts-attention-only"
            aria-pressed=${onlyAttention}
            onClick=${() => setOnlyAttention(v => !v)}
          >
            확인할 것 ${attentionCount}
          </button>
        `}
      </div>
      ${catalogObs.kind === 'failed' && html`<div role="alert" className="ap-error">프롬프트 목록을 읽지 못했습니다: ${catalogObs.error.message}</div>`}
      ${catalog !== null && catalog.held_back.length > 0 && html`
        <div role="alert" className="ap-error" data-testid="prompts-held-back">
          <div>저장했지만 서버가 쓰지 않는 글 ${catalog.held_back.length}개</div>
          ${catalog.held_back.map(h => html`
            <div key=${h.key} style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center', flexWrap: 'wrap' }}>
              <span className="mono" style=${{ fontSize: 'var(--fs-11)', overflowWrap: 'anywhere' }}>${h.key} (${h.bytes} bytes): ${h.reason}</span>
              ${canEdit && html`
                <${ConfirmButton}
                  label=${`${h.key} 지우기`}
                  question="지운 글은 되찾을 수 없습니다."
                  className="btn-ghost btn-compact"
                  testId="prompts-held-back-clear"
                  isWaiting=${writes.get(h.key)?.kind === 'sending'}
                  onConfirm=${() => void send({ action: 'clear', key: h.key })}
                >지우기<//>
              `}
            </div>
          `)}
        </div>
      `}
      <div ref=${listRef} className="pr-list" aria-label="프롬프트 목록" role="group">
        ${catalog === null
          ? html`<div className="dtable-absent">${catalogObs.kind === 'loading' ? '프롬프트 불러오는 중…' : '프롬프트 목록이 없습니다.'}</div>`
          : rows.length === 0
            ? html`<div className="dtable-absent">조건에 맞는 프롬프트가 없습니다.</div>`
            : groups.map(group => html`
              <section key=${group.title} className="pr-group" aria-label=${group.title}>
                <h4>${group.title}</h4>
                <div role="list">
                  ${group.prompts.map(({ entry: p, name, about }) => {
                    const index = rows.indexOf(p)
                    return html`
                      <div key=${p.key} role="listitem">
                        <button
                          type="button"
                          className="pr-row"
                          data-opens-detail
                          data-prompt-key=${p.key}
                          aria-current=${p.key === selectedKey ? 'true' : undefined}
                          data-kbd-cursor=${index === kbdCursorIndex ? 'true' : undefined}
                          onClick=${() => {
                            setKbdCursorIndex(index)
                            setPickedKey(p.key)
                          }}
                        >
                          <span className=${name === undefined ? 'mono' : undefined} style=${{ overflowWrap: 'anywhere' }}>${name ?? p.key}</span>
                          ${p.source !== 'file' && html`<${SourceChip} source=${p.source} />`}
                          ${p.override_default_moved && html`<${Chip} tone="warn">기본 글이 바뀜</${Chip}>`}
                          ${p.authoring_issues.length > 0 && html`<${Chip} tone="bad">작성 오류</${Chip}>`}
                          ${drafts.has(p.key) && html`<${Chip} tone="info">저장 안 함</${Chip}>`}
                          <span className="pr-row-about">${about}</span>
                        </button>
                      </div>
                    `
                  })}
                </div>
              </section>
            `)}
        ${canEdit && html`
          <p className="pr-elsewhere">Keeper가 스스로 깨어날 때 받는 글은 따로 있습니다. <${SettingsLink} page="keepers" section="start" /></p>
        `}
      </div>
    </div>
  `

  const detail = selected === null
    ? null
    : html`<${PromptDetail}
        key=${selected.key}
        prompt=${namedPrompt(selected, lang)}
        canEdit=${canEdit}
        draft=${drafts.get(selected.key)}
        onDraft=${setDraft}
        write=${writes.get(selected.key)}
        onSend=${send}
      />`

  if (!canReadPrompts) {
    return html`
      <div className="ap-tab-body" data-testid="settings-prompts">
        <header className="set-page-head">${title}</header>
        <div className="wka-card" role="status" data-testid="prompts-mode-notice" style=${{ fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          워크스페이스 구성원(Admin/Worker)만 공유 프롬프트와 프리셋을 조회할 수 있습니다.
        </div>
      </div>
    `
  }

  return html`
    <div ref=${rootRef} className="set-panel-fill" data-testid="settings-prompts">
      <header className="set-page-head">
        ${title}
        <div className="ap-viewseg" role="group" aria-label="프롬프트 화면 선택">
          ${SECTIONS.map(([id, label]) => html`
            <button key=${id} type="button" data-section=${id} aria-pressed=${section === id} className=${`ap-viewbtn ${section === id ? 'on' : ''}`} onClick=${() => setSection(id)}>
              ${label}
            </button>
          `)}
        </div>
      </header>
      ${!canEdit && html`
        <div className="wka-card" role="status" data-testid="prompts-admin-locked" style=${{ flexShrink: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-2)' }}>
          읽을 수만 있습니다. 프롬프트와 프리셋은 관리자가 고칩니다.
        </div>
      `}
      <${PresetFeedback} />
      <div style=${{ flex: '1 1 0%', minHeight: 0 }}>
        ${section === 'presets'
          ? html`<${PresetsPanel}
              canEdit=${canEdit}
              catalog=${catalog}
              onPromptsChanged=${() => { resourceCache.invalidateTopic('prompts'); return loadPromptCatalog('manual') }}
            />`
          : html`<${MasterDetail}
              masterLabel="프롬프트 목록"
              detailLabel="프롬프트"
              master=${master}
              detail=${detail}
              hasSelection=${selected !== null}
              selectionKey=${selectedKey}
              emptyDetail=${html`<div className="pr-pane dtable-absent">왼쪽에서 프롬프트를 고르세요.</div>`}
            />`}
      </div>
    </div>
  `
}
