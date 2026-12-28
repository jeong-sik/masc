import { useCallback, useLayoutEffect, useRef, useState } from 'react'
import { apiMutate, authSession, canAccessAdmin, isEpochCurrent } from '../../core'
import { accessLost, type ApiError } from '../../core/transport'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import { Schema } from '../../lib/wire-schema'

const text = Schema.NonEmptyString
const reference = Schema.Struct({
  identity: Schema.Struct({ source_id: text, package_id: text, name: text }),
  content_revision: text,
})
export type SkillReference = Schema.Schema.Type<typeof reference>

const loaded = Schema.Struct({
  status: Schema.Literal('ready'), reference, source_text: Schema.String,
  access: Schema.Literal('read_only', 'read_write'),
})
const archive = Schema.Struct({
  previous_content_revision: text,
  previous_body_root: Schema.Literal('workspace', 'source'),
  previous_body_path: text,
})
export type Archive = Schema.Schema.Type<typeof archive>
const decodeArchive = Schema.decodeUnknownResult(archive)

const decodeHistoryProblem = Schema.decodeUnknownResult(Schema.Struct({
  reason: Schema.Literal('root_unavailable', 'directory_unavailable', 'archive_unreadable',
    'archive_not_private', 'archive_mismatch', 'storage_failed'),
}))

function historyGuidance(body: unknown): string {
  const result = decodeHistoryProblem(body)
  if (!result.ok) return '보관하지 못한 이유를 서버에서 확인하세요.'
  switch (result.value.reason) {
    case 'root_unavailable': return '작업 공간 또는 스킬 소스 폴더의 소유자와 쓰기 권한을 확인하세요.'
    case 'directory_unavailable': return '보관 폴더를 만들 수 있는지, 같은 자리에 파일이나 링크가 있는지 확인하세요.'
    case 'archive_unreadable': return '기존 보관본의 소유자와 읽기 권한을 확인하세요. 링크된 파일은 사용할 수 없습니다.'
    case 'archive_not_private': return '소유자 외에 보관본에 접근할 수 있는 계정이 있는지 확인하세요.'
    case 'archive_mismatch': return '보관본이 이전 판과 다릅니다. 두 파일을 그대로 두고 내용을 비교하세요.'
    case 'storage_failed': return '보관본을 디스크에 기록했는지 알 수 없습니다. 남은 용량과 저장 장치 오류를 확인하세요.'
  }
}

const preview = Schema.Struct({ reference })
const saved = Schema.Union(
  Schema.Struct({ status: Schema.Literal('unchanged'), preview }),
  Schema.Struct({ status: Schema.Literal('saved_and_published'), preview, ...archive.fields }),
  Schema.Struct({ status: Schema.Literal('saved_but_unpublished'), preview, ...archive.fields, reason: Schema.String }),
)

function saveNote(status: Schema.Schema.Type<typeof saved>['status'], editedSinceSubmit: boolean): string | null {
  if (editedSinceSubmit) return '저장을 요청한 뒤에 쓴 내용은 아직 저장하지 않았습니다.'
  switch (status) {
    case 'saved_and_published': return 'SKILL.md를 저장했습니다.'
    case 'unchanged': return 'SKILL.md에 이미 같은 내용이 있습니다.'
    case 'saved_but_unpublished': return null
  }
}

export const skillKey = (skill: SkillReference | null): string =>
  skill ? `${skill.identity.source_id}:${skill.identity.package_id}:${skill.identity.name}` : ''

function sameSkill(a: SkillReference, b: SkillReference) {
  return a.identity.source_id === b.identity.source_id
    && a.identity.package_id === b.identity.package_id && a.identity.name === b.identity.name
}

function readReceipt(expected: SkillReference) {
  return Schema.decodeUnknownSync(loaded.pipe(Schema.filter<Schema.Schema.Type<typeof loaded>>(value =>
    sameSkill(value.reference, expected) && value.reference.content_revision === expected.content_revision)))
}

function saveReceipt(expected: SkillReference) {
  return Schema.decodeUnknownSync(saved.pipe(Schema.filter<Schema.Schema.Type<typeof saved>>(value => {
    const accepted = value.preview.reference
    return sameSkill(accepted, expected) && (value.status === 'unchanged'
      ? accepted.content_revision === expected.content_revision
      : value.previous_content_revision === expected.content_revision
        && accepted.content_revision !== expected.content_revision)
  })))
}

interface Selection {
  readonly visit: AbortController
  readonly skill: SkillReference
}

interface Draft extends Selection {
  readonly phase: 'open'
  readonly source: string
  readonly writable: boolean
  readonly reading: boolean
  readonly busy: boolean
  readonly note: string | null
  readonly error: string | null
  readonly history: Archive | null
}

type Editor = (Selection & { readonly phase: 'loading' })
  | (Selection & { readonly phase: 'failed'; readonly error: string })
  | Draft

interface UnpublishedSkill extends Selection {
  readonly key: string
  readonly reason: string
  readonly history: Archive
}

interface UnconfirmedDraft {
  readonly id: number
  readonly skill: SkillReference
  readonly source: string
  readonly error: string
  readonly history: Archive | null
}

const without = (key: string) => (items: readonly UnpublishedSkill[]) =>
  items.filter(item => item.key !== key)

function needsConfirmation(error: ApiError) {
  return error.code !== 'previous_body_not_saved' && (error.kind === 'server'
    || error.kind === 'network' || error.kind === 'aborted' || error.kind === 'timeout' || error.kind === 'decode')
}

function saveFailure(error: ApiError, skill: SkillReference) {
  if (error.code === 'source_read_only') {
    return '이 소스가 읽기 전용으로 바뀌었습니다. 편집한 글을 복사해 두세요.'
  }
  if (error.kind === 'conflict_cas') {
    return '다른 판이 있습니다. 편집한 글을 복사해 둔 뒤 목록을 새로고침하고 다시 여세요.'
  }
  if (error.code === 'previous_body_not_saved') {
    return `이전 원문을 보관할 수 없어 파일을 바꾸지 않았습니다. ${historyGuidance(error.body)}`
  }
  if (needsConfirmation(error)) {
    return `‘${skill.identity.name}’ 저장 결과를 확인하지 못했습니다. 편집한 글을 먼저 복사해 두세요. 목록을 새로고침하고 다시 열어 확인하세요. ${error.message}`
  }
  return `스킬을 저장하지 못했습니다. ${error.message}`
}

/** A visit owns one read and the editor opened by it. Opening even the same Skill
 * again starts a new visit. Writes may finish after the user leaves. */
export function useSkillEditor(epoch: number, canAdmin: boolean, refresh: () => void) {
  const [editor, setEditor] = useState<Editor | null>(null)
  const [unpublishedSkills, setUnpublished] = useState<readonly UnpublishedSkill[]>([])
  const [unsaved, setUnsaved] = useState<readonly UnconfirmedDraft[]>([])
  const submission = useRef(0)
  const active = useRef<AbortController | null>(null)
  const pending = useRef(new Map<AbortController, SkillReference>())
  const clear = useCallback(() => {
    active.current?.abort()
    active.current = null
    pending.current.clear()
    setEditor(null)
    setUnpublished([])
    setUnsaved([])
  }, [])
  useEpochAdvance(epoch, clear)
  useLayoutEffect(() => {
    if (!canAdmin) clear()
    return () => active.current?.abort()
  }, [canAdmin, clear])

  const open = useCallback(async (item: SkillReference) => {
    if (!isEpochCurrent(epoch) || !canAccessAdmin(authSession.peek())) return
    active.current?.abort()
    const visit = new AbortController()
    active.current = visit
    // Only the exact reference goes back to the editor API, never list metadata.
    const skill = { identity: item.identity, content_revision: item.content_revision }
    const outstanding = new Set(pending.current.keys())
    setEditor({ phase: 'loading', skill, visit })
    const result = await apiMutate('POST', '/api/v1/skills/editor/read', { reference: skill },
      { signal: visit.signal, decode: readReceipt(skill) })
    if (visit.signal.aborted || !isEpochCurrent(epoch) || !canAccessAdmin(authSession.peek())) return
    if (!result.ok) {
      setEditor({ phase: 'failed', skill, visit, error: `SKILL.md 읽기에 실패했습니다. ${result.error.message}` })
      return
    }
    const key = skillKey(skill)
    // Reopening the old revision while its save is in flight cannot settle
    // a publication failure. A read of another revision can.
    const stillAtStart = (saved: SkillReference) => saved.content_revision === skill.content_revision
    for (const [ticket, saved] of pending.current) {
      if (sameSkill(saved, skill) && !stillAtStart(saved)) pending.current.delete(ticket)
    }
    setUnpublished(items => items.filter(item => item.key !== key
      || (outstanding.has(item.visit) && stillAtStart(item.skill))))
    setEditor({
      phase: 'open', visit, skill, source: result.value.source_text, writable: result.value.access === 'read_write',
      reading: true, busy: false, note: null, error: null, history: null,
    })
  }, [epoch])

  const draft = editor?.phase === 'open' ? editor : null
  const current = () => draft && !draft.visit.signal.aborted && isEpochCurrent(epoch)
    && canAccessAdmin(authSession.peek())
  const change = (edit: (before: Draft) => Draft) => setEditor(before =>
    before?.phase === 'open' && before.visit === draft?.visit ? edit(before) : before)
  const setSource = (source: string) => change(before => before.writable ? { ...before, source, note: null } : before)
  const toggle = () => change(before => ({ ...before, reading: !before.reading }))

  const validate = async () => {
    if (!draft || draft.busy || !current()) return
    change(before => ({ ...before, busy: true, note: null }))
    const result = await apiMutate('POST', '/api/v1/skills/editor/preview',
      { reference: draft.skill, source_text: draft.source },
      { signal: draft.visit.signal, decode: Schema.decodeUnknownSync(Schema.Struct({ preview })) })
    if (!current()) return
    if (!result.ok && result.error.code === 'source_read_only') {
      const error = saveFailure(result.error, draft.skill)
      change(before => ({ ...before, writable: false, busy: false, error }))
      return
    }
    if (!result.ok && accessLost(result.error)) return clear()
    const note = !result.ok ? `검증에 실패했습니다. ${result.error.message}`
      : !sameSkill(result.value.preview.reference, draft.skill) ? '다른 스킬의 응답입니다. 다시 검증하세요.'
      : '검증 통과'
    change(before => ({ ...before, busy: false, note: before.source === draft.source ? note : null }))
  }

  const save = async () => {
    if (!draft?.writable || draft.busy || !current()) return
    const { skill } = draft
    const key = skillKey(skill)
    if (pending.current.has(draft.visit)) return
    pending.current.set(draft.visit, skill)
    const id = ++submission.current
    change(before => ({ ...before, busy: true, error: null, note: null }))
    const result = await apiMutate('POST', '/api/v1/skills/editor/save',
      { reference: skill, source_text: draft.source }, { decode: saveReceipt(skill) })
    if (!isEpochCurrent(epoch) || !canAccessAdmin(authSession.peek()) || active.current?.signal.aborted !== false) return
    if (result.ok || needsConfirmation(result.error)) refresh()
    // A publication failure still concerns its own Skill when another one is
    // open. A later successful read of that Skill already settled the notice.
    const unsettled = pending.current.delete(draft.visit)
    if (!result.ok) {
      const readOnly = result.error.code === 'source_read_only'
      if (!readOnly && accessLost(result.error)) {
        // Only this visit was refused. A confirmed session change clears all visits.
        if (current()) clear()
        return
      }
      const receipt = decodeArchive(result.error.body)
      const history = result.error.code === 'write_failed' && receipt.ok
        && receipt.value.previous_content_revision === skill.content_revision ? receipt.value : null
      const error = saveFailure(result.error, skill)
      if (!current()) {
        setUnsaved(items => [...items, { id, skill, source: draft.source, error, history }])
        return
      }
      change(before => ({ ...before, busy: false, history, error, writable: before.writable && !readOnly }))
      return
    }
    const saved = result.value
    if (unsettled && saved.status === 'saved_but_unpublished') {
      setUnpublished(items => [...without(key)(items), {
        key, skill, visit: draft.visit, reason: saved.reason, history: saved,
      }])
    } else if (unsettled && saved.status === 'saved_and_published') {
      setUnpublished(without(key))
    }
    if (!current()) return
    const history = saved.status === 'saved_and_published' ? saved : null
    // Only a confirmed publication advances the draft. A catalog refresh may
    // already name a later writer's version, which this editor has never read.
    change(before => ({
      ...before, busy: false, history, error: null,
      skill: saved.status === 'saved_and_published' ? saved.preview.reference : before.skill,
      note: saveNote(saved.status, before.source !== draft.source),
    }))
  }

  return {
    selectedSkill: editor?.skill ?? null, draft, open, validate, save, setSource, toggle, unpublishedSkills,
    unsaved, dismiss: (id: number) => setUnsaved(items => items.filter(item => item.id !== id)),
    error: editor && editor.phase !== 'loading' ? editor.error : null,
  }
}
