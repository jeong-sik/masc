/**
 * Lanes → Add-ons: the inputs of the picked module's declaration file, and the forms that join the module to
 * another module's output or edit flat scalar `[[binding.sources]]` entries. Drawn inside the declaration card,
 * which reads the file and saves the edited text; this section only says what to change.
 */

import { html } from '../../lib/html'
import { Fragment, useId, useLayoutEffect, useRef, useState, type SyntheticEvent } from 'react'
import { STUDY_CONTEXT } from './study-install'
import type { Result } from '../../lib/result'
import {
  ARTIFACT_VISIBILITIES,
  BOARD_VISIBILITIES,
  candidateKey,
  candidateLabel,
  NON_LANE_SOURCE_KINDS,
  parseNonNegativeInt,
  parseRecordPaths,
  RECORD_KINDS,
  suggestedRecordIdForKind,
  suggestedSourceId,
  suggestedSourceIdForKind,
  visibilityNarrowingNotice,
  type ArtifactVisibility,
  type BoardVisibility,
  type InputCandidate,
  type InputChange,
  type InputRow,
  type InputStanding,
  type NonLaneSourceKind,
  type RecordRow,
  type RecordSpec,
  type SourceSpec,
} from './addon-inputs'
import type { RackRecordKind, RackVisibility } from './addon-rack'

export interface AddonInputsSectionProps {
  /** null when the server's loader refuses the file: there is no reading of its inputs to show. */
  readonly rows: Result<readonly InputRow[], string> | null
  /** The outputs the file's run offers; empty when the file names no run this dashboard can read. */
  readonly candidates: readonly InputCandidate[]
  /** Current worker read visibility, used to warn before saving a narrowing `lane_output` wire. */
  readonly visibility?: RackVisibility | null
  /** Why nothing can be changed just now; null when it can. */
  readonly locked: string | null
  /** Makes the change, and answers whether it was saved. What was typed stays for another try when it was not. */
  readonly onChange: (change: InputChange) => Promise<boolean>
}

const STANDING_NOTE: Readonly<Record<InputStanding, string | null>> = {
  applied: null,
  file_only: 'worker에 아직 없음',
  worker_only: '파일에서 빠짐 · worker에 아직 남음',
}

interface SourceDraft {
  readonly path: string
  readonly installationId: string
  readonly clientId: string
  readonly tabId: string
  readonly targetId: string
  readonly environment: string
  readonly requestId: string
}

const EMPTY_DRAFT: SourceDraft = {
  path: '',
  installationId: '',
  clientId: '',
  tabId: '',
  targetId: '',
  environment: '',
  requestId: '',
}

function reads(row: InputRow): string {
  const { input, spec } = row
  switch (input.kind) {
    case 'lane_output':
      return `← ${input.installationId}${input.outputId === null ? ' · 출력 전체' : ` / ${input.outputId}`}`
    case 'browser_document':
      return spec?.kind === 'browser_document'
        ? `← ${input.installationId}의 문서 (tab #${spec.tabId})`
        : `← ${input.installationId}의 문서`
    case 'snapshot_file':
      return spec?.kind === 'snapshot_file' ? `snapshot_file · ${spec.path}` : input.kind
    case 'msx_capture':
    case 'dos_capture':
      return input.kind
  }
}

function buildSourceSpec(kind: NonLaneSourceKind, draft: SourceDraft): { readonly spec: SourceSpec } | { readonly reason: string } {
  switch (kind) {
    case 'msx_capture':
      return { spec: { kind: 'msx_capture' } }
    case 'dos_capture':
      return { spec: { kind: 'dos_capture' } }
    case 'snapshot_file': {
      const path = draft.path.trim()
      if (path === '') return { reason: '스냅샷 파일 경로를 적어 주세요.' }
      if (!path.startsWith('/')) return { reason: 'snapshot_file 경로는 / 로 시작하는 절대 경로여야 합니다.' }
      return { spec: { kind: 'snapshot_file', path } }
    }
    case 'browser_document': {
      const installationId = draft.installationId.trim()
      const clientId = draft.clientId.trim()
      const tabId = parseNonNegativeInt(draft.tabId)
      const targetId = draft.targetId.trim()
      const environment = draft.environment.trim()
      const requestId = draft.requestId.trim()
      if (installationId === '') return { reason: '브라우저 설치 id를 적어 주세요.' }
      if (clientId === '') return { reason: '브라우저 client_id (UUID)를 적어 주세요.' }
      if (tabId === null) return { reason: 'tab_id는 0 이상의 정수여야 합니다.' }
      if (targetId === '') return { reason: 'target_id를 적어 주세요.' }
      if (environment === '') return { reason: 'environment를 적어 주세요.' }
      if (requestId === '') return { reason: 'request_id를 적어 주세요.' }
      return {
        spec: {
          kind: 'browser_document',
          installationId,
          lane: 'live',
          clientId,
          tabId,
          targetId,
          environment,
          requestId,
        },
      }
    }
  }
}

export function AddonInputsSection({ rows, candidates, visibility = null, locked, onChange }: AddonInputsSectionProps) {
  const [chosen, setChosen] = useState('')
  /**
   * What the admin typed into the id field, an emptied field included; null while they have typed nothing. The
   * field then shows an id for the chosen output that no input of the file has, worked out each time it is drawn,
   * so it steps on when the file takes that id. The field always shows the id a press would send.
   */
  const [typedId, setTypedId] = useState<string | null>(null)
  const [sourceEditorOpen, setSourceEditorOpen] = useState(false)
  const [sourceKind, setSourceKind] = useState<NonLaneSourceKind>('snapshot_file')
  const [typedSourceId, setTypedSourceId] = useState<string | null>(null)
  const [draft, setDraft] = useState<SourceDraft>(EMPTY_DRAFT)
  const [editHint, setEditHint] = useState<string | null>(null)
  const idListId = useId()
  const sourceIdListId = useId()
  if (rows === null) {
    return html`
      <div className="dtable-absent" data-testid="addon-inputs-unread">
        서버가 이 선언을 읽지 못해서 입력을 여기서 고칠 수 없습니다. 「열기」로 글을 고쳐 주세요.
      </div>
    `
  }
  if (!rows.ok) {
    return html`<div className="rack-reason" data-testid="addon-inputs-unread">입력을 읽지 못했습니다: ${rows.error}</div>`
  }
  const inFile = rows.value.filter((row) => row.standing !== 'worker_only')
  const taken = inFile.map((row) => row.input.sourceId)
  const candidate = candidates.find((known) => candidateKey(known) === chosen) ?? null
  const narrowingNotice = visibilityNarrowingNotice(visibility, candidate)
  const shownId = typedId ?? (candidate === null ? '' : suggestedSourceId(candidate, taken))
  const sourceId = shownId.trim()
  const held = inFile.find((row) => row.input.sourceId === sourceId) ?? null
  // An id another kind of input holds is not a wire to move: replacing it would turn that input into this one.
  const heldByAnotherKind = held !== null && held.input.kind !== 'lane_output'
  const ready = candidate !== null && sourceId !== '' && !heldByAnotherKind
  const blocked = locked
    ?? (heldByAnotherKind ? '그 id는 다른 종류의 입력이 쓰고 있습니다.'
      : candidate !== null && sourceId === '' ? '입력 id를 적어 주세요.'
      : undefined)

  const shownSourceId = typedSourceId ?? suggestedSourceIdForKind(sourceKind, taken)
  const trimmedSourceId = shownSourceId.trim()
  const heldSource = inFile.find((row) => row.input.sourceId === trimmedSourceId) ?? null
  const heldByAnotherSourceKind = heldSource !== null && heldSource.input.kind !== sourceKind
  const built = buildSourceSpec(sourceKind, draft)
  const sourceReady = trimmedSourceId !== '' && !heldByAnotherSourceKind && 'spec' in built
  const sourceBlocked = locked
    ?? (heldByAnotherSourceKind ? '그 id는 다른 종류의 입력이 쓰고 있습니다.'
      : trimmedSourceId === '' ? '소스 id를 적어 주세요.'
      : 'reason' in built ? built.reason
      : undefined)

  const change = (asked: InputChange, resetSourceForm = false) => {
    void onChange(asked).then((saved) => {
      if (!saved || asked.kind === 'remove_source') return
      if (resetSourceForm) {
        setTypedSourceId(null)
        setDraft(EMPTY_DRAFT)
        setEditHint(null)
      } else {
        setChosen('')
        setTypedId(null)
      }
    })
  }

  const startEditRow = (row: InputRow) => {
    if (row.input.kind === 'lane_output') return
    const { spec } = row
    setSourceKind(row.input.kind)
    setTypedSourceId(row.input.sourceId)
    setSourceEditorOpen(true)
    if (spec === null) {
      setDraft(EMPTY_DRAFT)
      setEditHint('이 항목의 필드를 읽지 못했습니다. 「열기」로 원문을 고쳐 주세요.')
      return
    }
    setEditHint(null)
    switch (spec.kind) {
      case 'snapshot_file':
        setDraft({ ...EMPTY_DRAFT, path: spec.path })
        break
      case 'browser_document':
        setDraft({
          ...EMPTY_DRAFT,
          installationId: spec.installationId,
          clientId: spec.clientId,
          tabId: String(spec.tabId),
          targetId: spec.targetId,
          environment: spec.environment,
          requestId: spec.requestId,
        })
        break
      case 'msx_capture':
      case 'dos_capture':
        setDraft(EMPTY_DRAFT)
        break
    }
  }

  const updateDraft = (patch: Partial<SourceDraft>) => {
    setEditHint(null)
    setDraft((prev) => ({ ...prev, ...patch }))
  }

  return html`
    <div className="rack-inputs" role="group" aria-label="입력" data-testid="addon-inputs">
      <span className="rack-inputs-title">입력</span>
      ${rows.value.length === 0 && html`<span className="rack-inputs-none">입력 없음</span>`}
      <ul>
        ${rows.value.map((row) => html`
          <li key=${`${row.standing}:${row.input.sourceId}`} data-standing=${row.standing} data-source-id=${row.input.sourceId}>
            <span className="mono">${row.input.sourceId}</span>
            <span>${reads(row)}</span>
            ${STANDING_NOTE[row.standing] !== null && html`<span className="rack-inputs-note">${STANDING_NOTE[row.standing]}</span>`}
            ${row.standing !== 'worker_only' && row.input.kind !== 'lane_output' && html`
              <button type="button" className="btn-ghost" data-testid="addon-source-edit" aria-label=${`${row.input.sourceId} 편집`}
                disabled=${locked !== null} title=${locked ?? undefined}
                onClick=${() => startEditRow(row)}>편집</button>
            `}
            ${row.standing !== 'worker_only' && html`
              <button type="button" className="btn-ghost" data-testid="addon-input-remove" aria-label=${`${row.input.sourceId} 빼기`}
                disabled=${locked !== null} title=${locked ?? undefined}
                onClick=${() => change({ kind: 'remove_source', sourceId: row.input.sourceId, shown: row.entry })}>빼기</button>
            `}
          </li>
        `)}
      </ul>
      ${candidates.length === 0
        ? html`<span className="rack-inputs-none" data-testid="addon-inputs-no-candidates">이을 출력 없음 · 이 묶음에 도는 다른 모듈 없음</span>`
        : html`
          <span className="rack-inputs-join">
            <select aria-label="이을 출력" value=${chosen} disabled=${locked !== null}
              onChange=${(event: SyntheticEvent) => {
                setChosen((event.currentTarget as HTMLSelectElement).value)
                // Another choice fills the id in again where the field was left empty. Nothing else does: a button
                // that is off does not turn on by itself.
                if (typedId !== null && typedId.trim() === '') setTypedId(null)
              }}>
              <option value="">이을 출력 고르기</option>
              ${candidates.map((known) => html`<option key=${candidateKey(known)} value=${candidateKey(known)}>${candidateLabel(known)}</option>`)}
            </select>
            <input type="text" list=${idListId} value=${shownId} placeholder="입력 id" aria-label="입력 id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => setTypedId((event.currentTarget as HTMLInputElement).value)} />
            <datalist id=${idListId}>
              ${inFile.filter((row) => row.input.kind === 'lane_output').map((row) => html`<option key=${row.input.sourceId} value=${row.input.sourceId}></option>`)}
            </datalist>
            <button type="button" className="btn-ghost" data-testid="addon-input-join" disabled=${locked !== null || !ready} title=${blocked}
              onClick=${() => {
                if (candidate === null) return
                const source: SourceSpec = { kind: 'lane_output', to: candidate }
                change(held === null
                  ? { kind: 'add_source', sourceId, source }
                  : { kind: 'replace_source', sourceId, source, shown: held.entry })
              }}>${held === null ? '잇기' : '선 옮기기'}</button>
          </span>
          ${narrowingNotice !== null && html`
            <div className="rack-inputs-note" role="status" data-testid="addon-input-visibility-narrowing"
              style=${{ color: 'var(--warn-fg, var(--err-fg))' }}>
              ${narrowingNotice}
            </div>
          `}
        `}
      <details open=${sourceEditorOpen} data-testid="addon-source-editor"
        onToggle=${(event: SyntheticEvent) => setSourceEditorOpen((event.currentTarget as HTMLDetailsElement).open)}>
        <summary style=${{ cursor: 'pointer', color: 'var(--fg-2)' }}>다른 입력 소스 추가 · 바꾸기</summary>
        <div className="rack-inputs-join" style=${{ marginTop: 'var(--sp-1)' }}>
          <select aria-label="소스 종류" value=${sourceKind} disabled=${locked !== null}
            onChange=${(event: SyntheticEvent) => {
              const nextKind = (event.currentTarget as HTMLSelectElement).value as NonLaneSourceKind
              setSourceKind(nextKind)
              setEditHint(null)
              if (typedSourceId !== null && typedSourceId.trim() === '') setTypedSourceId(null)
            }}>
            ${NON_LANE_SOURCE_KINDS.map((kind) => html`<option key=${kind} value=${kind}>${kind}</option>`)}
          </select>
          <input type="text" list=${sourceIdListId} value=${shownSourceId} placeholder="소스 id" aria-label="소스 id"
            disabled=${locked !== null}
            onInput=${(event: SyntheticEvent) => setTypedSourceId((event.currentTarget as HTMLInputElement).value)} />
          <datalist id=${sourceIdListId}>
            ${inFile.filter((row) => row.input.kind === sourceKind).map((row) => html`<option key=${row.input.sourceId} value=${row.input.sourceId}></option>`)}
          </datalist>
          ${sourceKind === 'snapshot_file' && html`
            <input type="text" value=${draft.path} placeholder="/abs/path/snapshot.json" aria-label="스냅샷 경로"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ path: (event.currentTarget as HTMLInputElement).value })} />
          `}
          ${sourceKind === 'browser_document' && html`
            <input type="text" value=${draft.installationId} placeholder="installation_id" aria-label="브라우저 설치 id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ installationId: (event.currentTarget as HTMLInputElement).value })} />
            <input type="text" value=${draft.clientId} placeholder="client_id (UUID)" aria-label="브라우저 client_id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ clientId: (event.currentTarget as HTMLInputElement).value })} />
            <input type="text" inputMode="numeric" value=${draft.tabId} placeholder="tab_id" aria-label="브라우저 tab_id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ tabId: (event.currentTarget as HTMLInputElement).value })} />
            <input type="text" value=${draft.targetId} placeholder="target_id" aria-label="브라우저 target_id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ targetId: (event.currentTarget as HTMLInputElement).value })} />
            <input type="text" value=${draft.environment} placeholder="environment" aria-label="브라우저 environment"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ environment: (event.currentTarget as HTMLInputElement).value })} />
            <input type="text" value=${draft.requestId} placeholder="request_id" aria-label="브라우저 request_id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => updateDraft({ requestId: (event.currentTarget as HTMLInputElement).value })} />
            <span className="rack-inputs-note mono">lane=live</span>
          `}
          ${(sourceKind === 'msx_capture' || sourceKind === 'dos_capture') && html`
            <span className="rack-inputs-note">추가 필드 없음</span>
          `}
          <button type="button" className="btn-ghost" data-testid="addon-source-submit"
            disabled=${locked !== null || !sourceReady} title=${sourceBlocked}
            onClick=${() => {
              if (!('spec' in built)) return
              change(
                heldSource === null
                  ? { kind: 'add_source', sourceId: trimmedSourceId, source: built.spec }
                  : { kind: 'replace_source', sourceId: trimmedSourceId, source: built.spec, shown: heldSource.entry },
                true,
              )
            }}>${heldSource === null ? '소스 추가' : '소스 바꾸기'}</button>
        </div>
        ${editHint !== null && html`
          <div className="rack-inputs-note" data-testid="addon-source-edit-hint">${editHint}</div>
        `}
      </details>
    </div>
  `
}

export interface AddonRecordsSectionProps {
  readonly study?: boolean
  /** Parsed `binding.records` standing rows; omitted when the server refused the declaration file. */
  readonly rows: Result<readonly RecordRow[], string>
  /** Why nothing can be changed just now; null when it can. */
  readonly locked: string | null
  /** Makes the change, and answers whether it was saved. What was typed stays for another try when it was not. */
  readonly onChange: (change: InputChange) => Promise<boolean>
}

interface RecordDraft {
  readonly artifactVisibilities: readonly ArtifactVisibility[]
  readonly visibilities: readonly BoardVisibility[]
  readonly repositoryId: string
  readonly pathsText: string
}

const EMPTY_RECORD_DRAFT: RecordDraft = {
  artifactVisibilities: [],
  visibilities: ['public'],
  repositoryId: '',
  pathsText: '',
}

const UNREADABLE_RECORD_HINT = '이 항목의 필드를 읽지 못했습니다. 「열기」로 원문을 고쳐 주세요.'

function readsRecord(row: RecordRow): string {
  const { spec } = row
  if (spec === null) return row.record.kind
  switch (spec.kind) {
    case 'board':
      return `board · ${spec.visibilities.join(', ')}`
    case 'repository':
      return `repository · ${spec.repositoryId} (${spec.paths.join(' · ')})`
    case 'artifacts':
      return `게시된 Artifact · ${spec.visibilities.join(', ')}`
    case 'tasks':
    case 'goals':
    case 'world_memory':
    case 'wiki':
      return spec.kind
    case 'github_pulls':
      return `github_pulls · ${spec.repositoryId}`
  }
}

function buildRecordSpec(
  kind: RackRecordKind,
  draft: RecordDraft,
): { readonly spec: RecordSpec } | { readonly reason: string } {
  switch (kind) {
    case 'artifacts':
      if (draft.artifactVisibilities.length === 0) return { reason: '게시된 Artifact의 공개 범위를 골라 주세요.' }
      return { spec: { kind, visibilities: draft.artifactVisibilities } }
    case 'tasks':
    case 'goals':
    case 'world_memory':
    case 'wiki':
      return { spec: { kind } }
    case 'board':
      if (draft.visibilities.length === 0) return { reason: 'Board 공개 범위를 하나 이상 골라 주세요.' }
      return { spec: { kind: 'board', visibilities: draft.visibilities } }
    case 'repository': {
      const repositoryId = draft.repositoryId.trim()
      if (repositoryId === '') return { reason: 'repository_id를 적어 주세요.' }
      const parsed = parseRecordPaths(draft.pathsText)
      if (!parsed.ok) return { reason: parsed.error }
      return { spec: { kind: 'repository', repositoryId, paths: parsed.value } }
    }
    case 'github_pulls': {
      const repositoryId = draft.repositoryId.trim()
      if (repositoryId === '') return { reason: 'repository_id를 적어 주세요.' }
      return { spec: { kind: 'github_pulls', repositoryId } }
    }
  }
}

export function AddonRecordsSection({ rows, locked, onChange, study = false }: AddonRecordsSectionProps) {
  const [editorOpen, setEditorOpen] = useState(false)
  const [recordKind, setRecordKind] = useState<RackRecordKind>('board')
  const [typedId, setTypedId] = useState<string | null>(null)
  const [draft, setDraft] = useState<RecordDraft>(EMPTY_RECORD_DRAFT)
  const idListId = useId()
  const editor = useRef<HTMLSelectElement>(null)
  const moveToEditor = useRef(false)
  useLayoutEffect(() => {
    if (!moveToEditor.current) return
    moveToEditor.current = false
    editor.current?.focus()
  }, [editorOpen, recordKind])

  if (!rows.ok) {
    return html`<div className="rack-reason" data-testid="addon-records-unread">기록 권한을 읽지 못했습니다: ${rows.error}</div>`
  }

  const inFile = rows.value.filter((row) => row.standing !== 'worker_only')
  const context = STUDY_CONTEXT.find(source => source.kind === recordKind)
  const taken = inFile.map((row) => row.record.sourceId)
  const shownId = typedId ?? suggestedRecordIdForKind(recordKind, taken)
  const sourceId = shownId.trim()
  const held = inFile.find((row) => row.record.sourceId === sourceId) ?? null
  const heldByAnotherKind = held !== null && held.record.kind !== recordKind
  const heldUnreadable = held !== null && held.spec === null
  const built = buildRecordSpec(recordKind, draft)
  const ready = sourceId !== '' && !heldByAnotherKind && !heldUnreadable && 'spec' in built
  const blocked = locked
    ?? (heldByAnotherKind ? '그 id는 다른 종류의 기록 권한이 쓰고 있습니다.'
      : heldUnreadable ? UNREADABLE_RECORD_HINT
      : sourceId === '' ? '기록 권한 id를 적어 주세요.'
      : 'reason' in built ? built.reason
      : undefined)

  const submit = (asked: InputChange, reset = false) => {
    void onChange(asked).then((saved) => {
      if (!saved || !reset) return
      setTypedId(null)
      setDraft(EMPTY_RECORD_DRAFT)
    })
  }

  const startEditRow = (row: RecordRow) => {
    const { spec } = row
    setRecordKind(row.record.kind)
    setTypedId(row.record.sourceId)
    setEditorOpen(true)
    if (spec === null) {
      setDraft({ ...EMPTY_RECORD_DRAFT, visibilities: [] })
      return
    }
    switch (spec.kind) {
      case 'board':
        setDraft({ ...EMPTY_RECORD_DRAFT, visibilities: spec.visibilities })
        break
      case 'repository':
        setDraft({ ...EMPTY_RECORD_DRAFT, repositoryId: spec.repositoryId, pathsText: spec.paths.join('\n') })
        break
      case 'github_pulls':
        setDraft({ ...EMPTY_RECORD_DRAFT, repositoryId: spec.repositoryId })
        break
      case 'artifacts':
        setDraft({ ...EMPTY_RECORD_DRAFT, artifactVisibilities: spec.visibilities })
        break
      case 'tasks':
      case 'goals':
      case 'world_memory':
      case 'wiki':
        setDraft(EMPTY_RECORD_DRAFT)
        break
    }
  }

  const toggleVisibility = (vis: BoardVisibility, checked: boolean) => {
    setDraft((prev) => {
      const next = checked
        ? BOARD_VISIBILITIES.filter((v) => v === vis || prev.visibilities.includes(v))
        : prev.visibilities.filter((v) => v !== vis)
      return { ...prev, visibilities: next }
    })
  }

  const chooseRecord = (kind: RackRecordKind) => {
    if (editorOpen && recordKind === kind) {
      editor.current?.focus()
      return
    }
    moveToEditor.current = true
    setRecordKind(kind)
    setTypedId(null)
    setDraft(EMPTY_RECORD_DRAFT)
    setEditorOpen(true)
  }

  return html`
    <div className="rack-inputs" role="group" aria-label="기록 권한" data-testid="addon-records">
      <span className="rack-inputs-title">기록 권한</span>
      ${study && html`
        <fieldset className="study-setup" disabled=${locked !== null}>
          <legend>기억과 작업으로 출제</legend>
          <small>자료를 고른 뒤 권한 추가를 눌러야 저장됩니다. 본문과 풀이가 출제·채점 모델로 전송될 수 있습니다.</small>
          ${STUDY_CONTEXT.map(({ kind, label, scope }) => {
            const matches = rows.value.filter(row => row.record.kind === kind)
            const scopeId = idListId + '-' + kind
            return html`
              <${Fragment} key=${kind}>
                <div className="study-line">
                  <b>${label}</b>
                  ${matches.length ? matches.map(({ record, standing, spec }) => html`
                    <span key=${JSON.stringify([record.sourceId, standing])}>${record.sourceId} · ${spec === null
                      ? '원문 확인 필요' : standing === 'applied' ? '적용됨'
                        : standing === 'file_only' ? '저장됨 · 적용 대기' : '워커에만 남음'}</span>
                  `) : html`
                    <button type="button" className="btn-ghost" aria-label=${`${label} 선택`} aria-describedby=${scopeId}
                      onClick=${() => chooseRecord(kind)}>선택</button>
                  `}
                </div>
                <small id=${scopeId}>${scope}</small>
              <//>
            `
          })}
        </fieldset>
      `}
      ${rows.value.length === 0 && html`<span className="rack-inputs-none">기록 권한 없음</span>`}
      <ul>
        ${rows.value.map((row) => html`
          <li key=${`${row.standing}:${row.record.sourceId}`} data-standing=${row.standing} data-source-id=${row.record.sourceId}>
            <span className="mono">${row.record.sourceId}</span>
            <span>${readsRecord(row)}</span>
            ${STANDING_NOTE[row.standing] !== null && html`<span className="rack-inputs-note">${STANDING_NOTE[row.standing]}</span>`}
            ${row.standing !== 'worker_only' && html`
              <button type="button" className="btn-ghost" data-testid="addon-record-edit" aria-label=${`${row.record.sourceId} 편집`}
                disabled=${locked !== null} title=${locked ?? undefined}
                onClick=${() => startEditRow(row)}>편집</button>
              <button type="button" className="btn-ghost" data-testid="addon-record-remove" aria-label=${`${row.record.sourceId} 빼기`}
                disabled=${locked !== null} title=${locked ?? undefined}
                onClick=${() => submit({ kind: 'remove_record', sourceId: row.record.sourceId, shown: row.entry })}>빼기</button>
            `}
          </li>
        `)}
      </ul>
      <details open=${editorOpen} data-testid="addon-record-editor"
        onToggle=${(event: SyntheticEvent) => setEditorOpen((event.currentTarget as HTMLDetailsElement).open)}>
        <summary style=${{ cursor: 'pointer', color: 'var(--fg-2)' }}>기록 권한 추가 · 바꾸기</summary>
        <div className="rack-inputs-join" style=${{ marginTop: 'var(--sp-1)' }}>
          <select ref=${editor} aria-label="기록 권한 종류" value=${recordKind} disabled=${locked !== null}
            onChange=${(event: SyntheticEvent) => {
              setRecordKind((event.currentTarget as HTMLSelectElement).value as RackRecordKind)
              if (typedId !== null && typedId.trim() === '') setTypedId(null)
            }}>
            ${RECORD_KINDS.map((kind) => html`<option key=${kind} value=${kind}>${kind}</option>`)}
          </select>
          <input type="text" list=${idListId} value=${shownId} placeholder="source_id" aria-label="기록 권한 id"
            disabled=${locked !== null}
            onInput=${(event: SyntheticEvent) => setTypedId((event.currentTarget as HTMLInputElement).value)} />
          <datalist id=${idListId}>
            ${inFile.filter((row) => row.record.kind === recordKind).map((row) => html`<option key=${row.record.sourceId} value=${row.record.sourceId}></option>`)}
          </datalist>
          ${recordKind === 'board' && html`
            <span role="group" aria-label="Board 공개 범위" style=${{ display: 'inline-flex', flexWrap: 'wrap', gap: 'var(--sp-2)', alignItems: 'center' }}>
              ${BOARD_VISIBILITIES.map((vis) => html`
                <label key=${vis} style=${{ display: 'inline-flex', gap: 'var(--sp-1)', alignItems: 'center', fontSize: 'var(--fs-11)' }}>
                  <input type="checkbox" aria-label=${`visibility ${vis}`} checked=${draft.visibilities.includes(vis)}
                    disabled=${locked !== null}
                    onChange=${(event: SyntheticEvent) => toggleVisibility(vis, (event.currentTarget as HTMLInputElement).checked)} />
                  <span className="mono">${vis}</span>
                </label>
              `)}
            </span>
          `}
          ${recordKind === 'artifacts' && html`
            <fieldset className="study-setup">
              <legend>게시된 Artifact 본문</legend>
              ${ARTIFACT_VISIBILITIES.map((scope) => html`
                <label key=${scope}>
                  <input type="checkbox" checked=${draft.artifactVisibilities.includes(scope)}
                    disabled=${locked !== null}
                    onChange=${(event: SyntheticEvent<HTMLInputElement>) => {
                      const checked = event.currentTarget.checked
                      setDraft((prev) => ({ ...prev, artifactVisibilities: ARTIFACT_VISIBILITIES.filter((value) =>
                        value === scope ? checked : prev.artifactVisibilities.includes(value)) }))
                    }} />
                  ${scope === 'shared' ? '공유' : '비공개'}
                </label>
              `)}
              <small>선택한 본문은 이 Add-on에 설정한 모델로 전송될 수 있습니다.</small>
            </fieldset>
          `}
          ${context && html`
            <span className="rack-inputs-note">${context.scope} 본문은 이 Add-on에 설정한 모델로 전송될 수 있습니다.</span>
          `}
          ${(recordKind === 'repository' || recordKind === 'github_pulls') && html`
            <input type="text" value=${draft.repositoryId} placeholder="repository_id" aria-label="저장소 id"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => {
                const repositoryId = (event.currentTarget as HTMLInputElement).value
                setDraft((prev) => ({ ...prev, repositoryId }))
              }} />
          `}
          ${recordKind === 'repository' && html`
            <textarea rows=${2} value=${draft.pathsText} placeholder=${'lib/\nREADME.md'} aria-label="저장소 경로"
              disabled=${locked !== null}
              onInput=${(event: SyntheticEvent) => {
                const pathsText = (event.currentTarget as HTMLTextAreaElement).value
                setDraft((prev) => ({ ...prev, pathsText }))
              }} />
            <span className="rack-inputs-note">경로는 한 줄에 하나씩</span>
          `}
          ${recordKind === 'wiki' && html`
            <span className="rack-inputs-note">추가 필드 없음</span>
          `}
          <button type="button" className="btn-ghost" data-testid="addon-record-submit"
            disabled=${locked !== null || !ready} title=${blocked}
            onClick=${() => {
              if (!ready || !('spec' in built)) return
              submit(
                held === null
                  ? { kind: 'add_record', sourceId, record: built.spec }
                  : { kind: 'replace_record', sourceId, record: built.spec, shown: held.entry },
                true,
              )
            }}>${held === null ? '권한 추가' : '권한 바꾸기'}</button>
        </div>
        ${heldUnreadable && !heldByAnotherKind && html`
          <div className="rack-inputs-note" data-testid="addon-record-edit-hint">${UNREADABLE_RECORD_HINT}</div>
        `}
      </details>
    </div>
  `
}
