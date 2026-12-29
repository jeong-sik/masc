/**
 * Presets: list, read, save, restore and delete (#32777).
 *
 * - The list counts what each preset holds; picking one reads it whole
 *   (`preset-detail.ts`). Directories the server could not read are listed
 *   with its reason and can be deleted; the server's delete does not load a
 *   preset first.
 * - Saving snapshots the live state under a new name (`/create`). When the
 *   name is taken the server answers 409, and the operator chooses to
 *   replace that preset (`POST /api/v1/presets`) or not. The name and the
 *   description that met the 409 are kept with the other write outcomes, so
 *   the choice is still there after leaving the page.
 * - A restore changes prompt overrides and the `_autosave` preset, so both
 *   the preset list and the prompt catalog are read again afterwards.
 * - Transport decodes only a 2xx answer, so an answer that fails to decode is
 *   a change the server made: the lists are read again and the operator is
 *   told the answer was unreadable, not that the change failed. When no
 *   answer came back (network, timeout, a 5xx), the outcome is unknown: the
 *   lists are read again and the operator is told so.
 * - After any write the preset on screen when the answer arrives is read
 *   again, so the detail never shows what a save or restore just replaced.
 *   Refresh reads the list, that preset and the prompt catalog again, and
 *   clicking the selected row reads its preset again.
 * - The write in flight and what it left live in `preset-writes.ts`, outside
 *   this view. Failed answers are read by `failureOutcome`, the same function
 *   the shared prompts use.
 */

import { announceRuntimeTomlWritten, announceRuntimeTomlWriteUncertain } from '../../lib/runtime-toml-source-generation'
import { html } from '../../lib/html'
import { isEditableTarget, isImeComposing, preventRepeatedEnter } from '../../lib/keyboard'
import { listNavDelta, nextNavIndex } from '../../lib/list-keyboard-shortcuts'
import { useEffect, useId, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import { graphql } from 'relay-runtime'
import type { PresetDetailOverrides_catalog$key } from '../../__generated__/PresetDetailOverrides_catalog.graphql'
import type {
  PresetsPanelListingQuery,
  PresetsPanelListingQuery$data,
} from '../../__generated__/PresetsPanelListingQuery.graphql'
import { apiMutate, authSession, canAccessAdmin, canAccessMemberWorkspace, resourceCache, sessionEpoch, type ApiError } from '../../core'
import { useUnnamedReads } from '../../core/followed-reads'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resolveCopy } from '../../lib/copy'
import { err, ok, type Result } from '../../lib/result'
import { TimeAgo } from '../../components/common/time-ago'
import { MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives'
import { pushShellToast } from '../../shell/shell-state'
import { settingsPageTitle } from '../settings/settings-catalog'
import { Chip } from './prompt-chip'
import { loadPresetShow, PresetDetail } from './preset-detail'
import { restoreSummary } from './preset-restore-report'
import {
  beginWrite,
  dismissTaken,
  endUnsettled,
  finishWrite,
  markShownPreset,
  presetWriteState,
  shownPreset,
  type Settled,
  type TakenName,
} from './preset-writes'
import { promptEditsFor } from './prompt-edits'
import { fieldStyle } from './prompt-styles'
import {
  AUTOSAVE_PRESET,
  decodePresetDeleted,
  decodePresetRestored,
  decodePresetSaved,
  isValidPresetName,
  type PresetDeleted,
  type PresetListing,
  type PresetRestored,
  type PresetSaved,
} from './presets-wire'
import { rereadPrompts } from './prompts-read'
import { failureOutcome } from './write-outcome'
import { decodeFailed } from '../../core/transport'

export const PRESET_LISTING_CACHE_KEY = 'runtime:presets'

/** Added to a success toast when a list read after the write failed. */
const LISTS_UNREAD = ' 목록은 다시 읽지 못했습니다.'

const presetsPanelListingQuery = graphql`
  query PresetsPanelListingQuery {
    presets {
      presets {
        name
        description
        createdAt
        overrideCount
        overrideKeys
        keepers
        assignmentCount
        laneCount
      }
      unreadable {
        name
        reason
      }
    }
  }
`

function mapPresetListingData(
  data: PresetsPanelListingQuery$data['presets'] | null | undefined,
): Result<PresetListing, ApiError> {
  if (!data || !Array.isArray(data.presets) || !Array.isArray(data.unreadable)) {
    return err(decodeFailed('프리셋 목록 응답에 presets 또는 unreadable 배열이 없습니다.', 'invalid_preset_listing'))
  }
  return ok({
    ok: true,
    presets: data.presets.map((p) => ({
      name: p.name,
      description: p.description,
      created_at: p.createdAt,
      override_count: p.overrideCount,
      override_keys: [...p.overrideKeys],
      keepers: [...p.keepers],
      assignment_count: p.assignmentCount,
      lane_count: p.laneCount,
    })),
    unreadable: data.unreadable.map((u) => ({
      name: u.name,
      reason: u.reason,
    })),
  })
}

function loadPresetListing(reason: 'mount' | 'manual') {
  return resourceCache.fetch<PresetListing>(
    PRESET_LISTING_CACHE_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<PresetsPanelListingQuery>(presetsPanelListingQuery, {}, { signal })
      if (!res.ok) return res
      return mapPresetListingData(res.value.presets)
    },
    { ttlMs: 30_000, topics: ['presets'], reason },
  )
}


export interface PresetsPanelProps {
  readonly canEdit: boolean
  /** The shared prompts as the page read them; `null` until it has. */
  readonly catalog: PresetDetailOverrides_catalog$key | null
}

export function PresetsPanel({ canEdit, catalog }: PresetsPanelProps) {
  const session = authSession.value
  const canReadPresets = canAccessMemberWorkspace(session)
  const epoch = sessionEpoch.value
  const obs = resourceCache.observe<PresetListing>(PRESET_LISTING_CACHE_KEY).value
  const [selected, setSelected] = useState<string | null>(null)
  const [filterQuery, setFilterQuery] = useState('')
  const [name, setName] = useState('')
  const [description, setDescription] = useState('')
  const [unreadableDelete, setUnreadableDelete] = useState<string | null>(null)
  const filterInputRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLDivElement>(null)
  const nameErrId = useId()
  // Kept outside this component: the answer can arrive after the operator
  // left the page, and the form's own fields are gone by then.
  const { busy, taken } = presetWriteState(epoch)
  const promptDrafts = [...promptEditsFor(epoch).drafts.keys()]

  useEffect(() => {
    if (!canReadPresets) return
    void loadPresetListing('mount')
  }, [epoch, canReadPresets])
  useUnnamedReads(() => { if (canReadPresets) void loadPresetListing('mount') })

  // An answer reads the preset on screen then, not the one when it left.
  useLayoutEffect(() => {
    markShownPreset(selected)
    return () => markShownPreset(null)
  }, [selected])

  const listing = obs.kind === 'value' ? obs.data : null
  const normalizedFilter = filterQuery.trim().toLowerCase()
  const filterActive = normalizedFilter !== ''
  const visiblePresets = useMemo(() => {
    if (listing === null) return []
    if (normalizedFilter === '') return listing.presets
    const tokens = normalizedFilter.split(/\s+/)
    return listing.presets.filter((p) => {
      const haystack = [p.name, p.description, ...p.override_keys, ...p.keepers].join(' ').toLowerCase()
      return tokens.every((token) => haystack.includes(token))
    })
  }, [listing, normalizedFilter])
  const trimmed = name.trim()
  const nameOk = isValidPresetName(trimmed)

  useEffect(() => {
    if (!canReadPresets) return
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (document.querySelector('[aria-modal="true"], dialog[open]') !== null) return
      if (isEditableTarget(event.target)) return
      if (event.key === '/' && !event.altKey && !event.ctrlKey && !event.metaKey) {
        const input = filterInputRef.current
        if (!input) return
        event.preventDefault()
        input.focus()
        if (input.value !== '') input.select()
        return
      }
      const action = listNavDelta(event, { arrows: 'outside-vlist', homeEnd: 'outside-vlist' })
      if (action === null || action === 'enter' || visiblePresets.length === 0) return
      event.preventDefault()
      const currentIdx = selected === null ? -1 : visiblePresets.findIndex((p) => p.name === selected)
      const nextIdx = action === 'home' ? 0
        : action === 'end' ? visiblePresets.length - 1
          : nextNavIndex(currentIdx, visiblePresets.length, action)
      const nextPreset = visiblePresets[nextIdx]
      if (!nextPreset || nextPreset.name === selected) return
      setSelected(nextPreset.name)
      const rowButton = listRef.current?.querySelectorAll<HTMLButtonElement>('[data-preset-row]')[nextIdx]
      rowButton?.scrollIntoView?.({ block: 'nearest' })
    }
    window.addEventListener('keydown', handleKeyDown)
    return () => window.removeEventListener('keydown', handleKeyDown)
  }, [canReadPresets, visiblePresets, selected])

  const handleFilterKeyDown = (event: ReactKeyboardEvent<HTMLInputElement>) => {
    if (event.key !== 'Escape' || isImeComposing(event)) return
    event.preventDefault()
    event.stopPropagation()
    if (filterQuery !== '') {
      setFilterQuery('')
    } else {
      event.currentTarget.blur()
    }
  }

  /** Resolves to whether the lists could be read again: the presets, and the prompts when asked. */
  const reread = async (alsoPrompts: boolean): Promise<boolean> => {
    resourceCache.invalidateTopic('presets')
    const shown = shownPreset()
    const [listingRead, arePromptsRead] = await Promise.all([
      // A read that a later one replaced answers with the cache; join the later one.
      loadPresetListing('manual').then(read => (read.kind === 'value' && read.stale ? loadPresetListing('mount') : read)),
      alsoPrompts ? rereadPrompts() : true,
      shown === null ? null : loadPresetShow(shown, 'manual'),
    ])
    return listingRead.kind === 'value' && arePromptsRead
  }

  /** A write ends when the lists read after it do, and says whether that read succeeded. */
  const settle = async <T,>(res: Result<T, ApiError>, alsoPrompts: boolean): Promise<Settled<T>> => {
    const failure = res.ok ? null : failureOutcome(res.error.kind)
    // A refusal changed nothing; any other answer may have.
    const read = failure === 'refused' ? null : await reread(alsoPrompts)
    const readNote = read === true ? '목록을 다시 읽었습니다.' : '목록도 다시 읽지 못했습니다.'
    if (res.ok) return { kind: 'done', value: res.value, listsRead: read === true }
    switch (failureOutcome(res.error.kind)) {
      case 'refused':
        return { kind: 'refused', why: `실행하지 못했습니다: ${res.error.message}` }
      case 'applied':
        return { kind: 'unreadable', why: `서버가 요청을 받았지만 응답을 읽지 못했습니다 (${res.error.message}). ${readNote}` }
      case 'unknown':
        return { kind: 'unknown', why: `결과를 알 수 없습니다 (${res.error.message}). ${readNote}` }
    }
  }

  const save = async (target: TakenName, replace: boolean) => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!beginWrite(epoch, { target: target.name, action: '저장' })) return
    const res = await apiMutate<PresetSaved>('POST', replace ? '/api/v1/presets' : '/api/v1/presets/create', target, { decode: decodePresetSaved })
    if (epoch !== sessionEpoch.peek()) return
    if (!res.ok && res.error.kind === 'conflict_cas') {
      finishWrite(epoch, { taken: target })
      pushShellToast(`${target.name} 프리셋이 이미 있어 저장하지 않았습니다. 「${resolveCopy(settingsPageTitle('presets'))}」 화면에서 덮어쓸지 선택하세요.`, 'warning')
      return
    }
    const out = await settle(res, false)
    if (epoch !== sessionEpoch.peek()) return
    if (out.kind === 'done') {
      finishWrite(epoch)
      pushShellToast(`${out.value.preset.name} 프리셋에 지금 상태를 ${replace ? '덮어썼습니다' : '저장했습니다'}.${out.listsRead ? '' : LISTS_UNREAD}`, 'success')
    } else {
      endUnsettled(epoch, { target: target.name, action: '저장' }, out)
      if (out.kind !== 'unreadable') return
    }
    setName('')
    setDescription('')
    setSelected(target.name)
    void loadPresetShow(target.name, 'manual')
  }

  const restore = async (target: string) => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!beginWrite(epoch, { target, action: '복원' })) return
    const res = await apiMutate<PresetRestored>('POST', '/api/v1/presets/restore', { name: target }, { decode: decodePresetRestored })
    if (epoch !== sessionEpoch.peek()) return
    if (res.ok && res.value.report.runtime.status === 'committed') {
      announceRuntimeTomlWritten()
    } else if (!res.ok && failureOutcome(res.error.kind) !== 'refused') {
      announceRuntimeTomlWriteUncertain()
    }
    const out = await settle(res, true)
    if (epoch !== sessionEpoch.peek()) return
    if (out.kind !== 'done') {
      endUnsettled(epoch, { target, action: '복원' }, out)
      return
    }
    const report = out.value.report
    finishWrite(epoch, { report })
    const summary = restoreSummary(report)
    pushShellToast(`${report.restored}: ${summary.text}. 이전 상태는 ${report.autosave}에 있습니다.${out.listsRead ? '' : LISTS_UNREAD}`, summary.tone)
  }

  const remove = async (target: string) => {
    if (!canAccessAdmin(authSession.peek())) return
    if (!beginWrite(epoch, { target, action: '삭제' })) return
    const res = await apiMutate<PresetDeleted>('POST', '/api/v1/presets/delete', { name: target }, { decode: decodePresetDeleted })
    if (epoch !== sessionEpoch.peek()) return
    setUnreadableDelete(null)
    const out = await settle(res, false)
    if (epoch !== sessionEpoch.peek()) return
    if (out.kind === 'done') {
      finishWrite(epoch)
      pushShellToast(`${out.value.deleted} 프리셋을 삭제했습니다.${out.listsRead ? '' : LISTS_UNREAD}`, 'success')
    } else {
      endUnsettled(epoch, { target, action: '삭제' }, out)
      if (out.kind !== 'unreadable') return
    }
    setSelected(current => (current === target ? null : current))
  }

  const master = html`
    <div className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', height: '100%', minHeight: 0 }}>
      <div className="wka-h">
        <h3>프리셋 (${listing === null ? '—' : listing.presets.length})</h3>
        <${RefreshButton} onRefresh=${() => reread(true)} />
      </div>
      <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
        지금 쓰는 모델 순서와 지시문을 이름을 붙여 저장해 두고, 나중에 한 번에 되돌립니다. 내부 작업 설정과 고친 공유 프롬프트도 함께 저장합니다.
      </div>
      ${canEdit && html`
        <form
          data-testid="preset-save-form"
          style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}
          onSubmit=${(e: SyntheticEvent) => { e.preventDefault(); if (nameOk) void save({ name: trimmed, description }, false) }}
        >
          <div style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
            <input aria-label="새 프리셋 이름" placeholder="이름 (영문)" value=${name} disabled=${busy}
              aria-invalid=${trimmed !== '' && !nameOk ? 'true' : undefined}
              aria-describedby=${trimmed !== '' && !nameOk ? nameErrId : undefined}
              onInput=${(e: SyntheticEvent) => { setName((e.currentTarget as HTMLInputElement).value); dismissTaken(epoch) }}
              style=${{ ...fieldStyle, minWidth: 0, flex: '1 1 8rem' }} />
            <input aria-label="새 프리셋 설명" placeholder="설명 (선택)" value=${description} disabled=${busy}
              onInput=${(e: SyntheticEvent) => { setDescription((e.currentTarget as HTMLInputElement).value); dismissTaken(epoch) }}
              style=${{ ...fieldStyle, minWidth: 0, flex: '2 1 12rem' }} />
            <button type="submit" className="btn-primary" data-testid="preset-save" disabled=${busy || !nameOk}>지금 상태 저장</button>
          </div>
          ${trimmed !== '' && !nameOk && html`<div id=${nameErrId} role="alert" className="ap-field-error" style=${{ fontSize: 'var(--fs-11)', color: 'var(--warn-fg)' }}>이름에는 영문, 숫자, 점, 밑줄, 하이픈만 쓸 수 있습니다.</div>`}
          ${taken !== null && html`
            <div className="ap-inline-panel ap-inline-panel--err" data-testid="preset-taken">
              <span role="alert" style=${{ fontSize: 'var(--fs-12)', color: 'var(--err-fg)' }}><span className="mono">${taken.name}</span> 프리셋이 이미 있습니다. 지금 상태로 덮어쓰시겠습니까?</span>
              <div style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
                <button type="button" className="btn-primary ap-danger-solid" data-testid="preset-replace" disabled=${busy} onKeyDown=${preventRepeatedEnter} onClick=${() => void save(taken, true)}>덮어쓰기</button>
                <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => dismissTaken(epoch)}>취소</button>
              </div>
            </div>
          `}
        </form>
      `}
      <div role="search" aria-label="프리셋 필터" data-testid="preset-filter-bar"
        style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', minWidth: 0 }}>
        <input
          ref=${filterInputRef}
          type="search"
          enterKeyHint="search"
          data-testid="preset-filter-input"
          data-shortcut-search="true"
          aria-label="프리셋 필터"
          placeholder="이름, 설명, Keeper로 찾기 (/)"
          value=${filterQuery}
          onInput=${(e: SyntheticEvent<HTMLInputElement>) => setFilterQuery(e.currentTarget.value)}
          onKeyDown=${handleFilterKeyDown}
          style=${{ ...fieldStyle, flex: '1 1 10rem', minWidth: 0 }}
        />
        ${listing !== null && html`
          <span className="mono tnum" data-testid="preset-filter-count"
            role=${filterActive ? 'status' : undefined}
            style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', whiteSpace: 'nowrap' }}>
            ${filterActive ? `${visiblePresets.length} / ${listing.presets.length}` : `전체 ${listing.presets.length}`}
          </span>
        `}
        ${filterActive && html`
          <button
            type="button"
            className="btn-ghost btn-compact"
            data-testid="preset-filter-clear"
            onClick=${() => {
              setFilterQuery('')
              filterInputRef.current?.focus()
            }}
          >지우기</button>
        `}
      </div>
      ${obs.kind === 'failed' && html`<div role="alert" className="ap-error">프리셋 목록을 읽지 못했습니다: ${obs.error.message}</div>`}
      ${listing !== null && listing.unreadable.length > 0 && html`
        <div className="ap-error" data-testid="presets-unreadable">
          <div role="alert">읽지 못한 프리셋 ${listing.unreadable.length}개</div>
          ${listing.unreadable.map(u => html`
            <div key=${u.name} style=${{ display: 'flex', gap: 'var(--sp-2)', alignItems: 'center', flexWrap: 'wrap' }}>
              <span className="mono" style=${{ fontSize: 'var(--fs-11)', overflowWrap: 'anywhere' }}>${u.name}: ${u.reason}</span>
              ${canEdit && isValidPresetName(u.name) && (unreadableDelete === u.name
                ? html`
                  <button type="button" className="btn-primary btn-compact ap-danger-solid" data-testid="preset-unreadable-delete-go" disabled=${busy} onKeyDown=${preventRepeatedEnter} onClick=${() => void remove(u.name)}>정말 삭제</button>
                  <button type="button" className="btn-ghost btn-compact" disabled=${busy} onClick=${() => setUnreadableDelete(null)}>취소</button>
                `
                : html`<button type="button" className="btn-ghost btn-compact" data-testid="preset-unreadable-delete" disabled=${busy} onClick=${() => setUnreadableDelete(u.name)}>삭제</button>`)}
            </div>
          `)}
        </div>
      `}
      <div ref=${listRef} role="list" aria-label="프리셋 목록" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', overflowY: 'auto', minHeight: 0 }}>
        ${listing === null
          ? html`<div className="dtable-absent">${obs.kind === 'loading' ? '프리셋 불러오는 중…' : '프리셋 목록이 없습니다.'}</div>`
          : listing.presets.length === 0
            ? html`<div className="dtable-absent">저장한 프리셋이 없습니다.</div>`
            : visiblePresets.length === 0
              ? html`
                <div className="dtable-absent" style=${{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 'var(--sp-2)' }}>
                  <span data-testid="preset-filter-empty">필터와 일치하는 프리셋이 없습니다.</span>
                  <button
                    type="button"
                    className="btn-ghost btn-compact"
                    onClick=${() => {
                      setFilterQuery('')
                      filterInputRef.current?.focus()
                    }}
                  >검색어 지우기</button>
                </div>
              `
              : visiblePresets.map(p => html`
              <div key=${p.name} role="listitem">
                <button type="button" className="btn-ghost" data-preset-row=${p.name} aria-current=${p.name === selected ? 'true' : undefined}
                  data-opens-detail
                  onClick=${() => (p.name === selected ? void loadPresetShow(p.name, 'manual') : setSelected(p.name))}
                  style=${{ display: 'flex', flexDirection: 'column', alignItems: 'stretch', gap: 'var(--sp-0)', width: '100%', textAlign: 'left', background: p.name === selected ? 'var(--bg-4)' : undefined }}>
                  <span style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
                    <span className="mono" style=${{ fontSize: 'var(--fs-12)', overflowWrap: 'anywhere' }}>${p.name}</span>
                    ${p.name === AUTOSAVE_PRESET && html`<${Chip} tone="info" title="복원은 그 직전 상태를 이 이름으로 저장합니다">복원할 때마다 덮어씀</${Chip}>`}
                  </span>
                  <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', overflowWrap: 'anywhere' }}>${p.description}</span>
                  <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                    Keeper 모델 ${p.assignment_count} · 내부 작업 ${p.lane_count} · 지시문 ${p.keepers.length} · 공유 프롬프트 ${p.override_count} · <${TimeAgo} timestamp=${p.created_at} />
                  </span>
                </button>
              </div>
            `)}
      </div>
    </div>
  `

  const detail = selected === null
    ? null
    : html`
      <${PresetDetail} key=${selected} name=${selected} catalog=${catalog} promptDrafts=${promptDrafts} canEdit=${canEdit} busy=${busy} onRestore=${restore} onDelete=${remove} />
    `

  return html`
    <${MasterDetail}
      masterLabel="프리셋 목록"
      detailLabel="프리셋"
      master=${master}
      detail=${detail}
      hasSelection=${selected !== null}
      selectionKey=${selected}
      emptyDetail=${html`<div className="wka-card dtable-absent">목록에서 프리셋을 선택하면 해당 프리셋이 변경할 항목을 모두 표시합니다.</div>`}
    />
  `
}
