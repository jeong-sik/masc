import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import {
  useEffect,
  useId,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
  type SubmitEvent as ReactSubmitEvent,
  type SyntheticEvent,
} from 'react'
import {
  AttachmentComposer,
  attachmentsBlockSend,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../components/attachments/attachment-composer'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { ReadState } from '../../components/common/read-state'
import { fetchPublishedArtifact, publishArtifact, type ArtifactWorkspace } from '../../api/published-artifacts'
import { authSession, canAccessMemberWorkspace, canManageWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { useLateRead } from '../../core/late-read'
import type { ServerRead } from '../../core/observer-notice'
import { resourceCache } from '../../core/resource-cache'
import { attachmentUrlForId, extractAttachmentIdFromPath, isValidPublishedArtifactId } from '../../lib/keeper-media'
import {
  PUBLISHED_ARTIFACTS_LIST_KEY, readPublishedArtifactsList, type ArtifactListBundle,
} from '../knowledge/artifact-observations'
import { type PublishedArtifactItem } from '../knowledge/types'
import { readWorkspacePrecondition } from './types'
import './work-materials.css'
import { ROUTE, entityPath } from '../../routes/paths'
import { isRecord } from '../../lib/type-guards'
import { asSafeInt } from '../../lib/json-coerce'

type MaterialTarget = { readonly kind: 'goal' | 'task'; readonly id: string }
type Publication = 'idle' | 'publishing' | 'unconfirmed'
const MATERIAL_READS: readonly ServerRead[] = ['published_artifacts']

function markdownLabel(label: string): string {
  return label.replace(/([\\\[\]])/g, '\\$1').replace(/[\r\n]/g, ' ')
}

function MaterialPreview({ artifact, onNavigate }: {
  artifact: PublishedArtifactItem; onNavigate: (path: string) => void
}) {
  const epoch = sessionEpoch.value
  const [read, setRead] = useState<
    { kind: 'loading' } | { kind: 'ready'; content: string } | { kind: 'failed' }
  >({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)
  const route = entityPath(ROUTE.knowledgeArtifacts, artifact.id)
  useEffect(() => {
    if (artifact.format !== 'markdown') return undefined
    setRead({ kind: 'loading' })
    const controller = new AbortController()
    void fetchPublishedArtifact(artifact.id, String(artifact.revision), controller.signal)
      .then((doc) => {
        if (!controller.signal.aborted && isEpochCurrent(epoch)) setRead({ kind: 'ready', content: doc.content })
      })
      .catch(() => {
        if (!controller.signal.aborted && isEpochCurrent(epoch)) setRead({ kind: 'failed' })
      })
    return () => controller.abort()
  }, [artifact.id, artifact.format, artifact.revision, attempt, epoch])

  return html`
    <div className="work-material-preview">
      ${artifact.format === 'markdown' && (read.kind === 'ready'
        ? html`<${MarkdownContent} text=${read.content} document onNavigate=${onNavigate} />`
        : read.kind === 'loading'
          ? html`<p role="status" className="wk-muted-sm">자료 불러오는 중…</p>`
          : html`<div className="wk-notice wk-notice--warn">자료를 불러오지 못했습니다.
              <button type="button" className="btn-ghost" onClick=${() => setAttempt(attempt + 1)}>다시 불러오기</button>
            </div>`)}
      <a href=${`#${route}`} onClick=${(event: ReactMouseEvent) => {
        if (!event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) {
          event.preventDefault()
          onNavigate(route)
        }
      }}>Artifact에서 열기 ↗</a>
    </div>
  `
}

export function WorkMaterials({ target, onNavigate }: {
  target: MaterialTarget; onNavigate: (path: string) => void
}) {
  const epoch = sessionEpoch.value
  const session = authSession.value
  const readable = canAccessMemberWorkspace(session)
  const writable = canManageWorkspaceContent(session)
  const observation = resourceCache.observeKeepingLastValue<ArtifactListBundle>(PUBLISHED_ARTIFACTS_LIST_KEY).value
  const late = useLateRead(observation)
  const linked = observation.kind === 'value'
    ? observation.data.artifacts.filter((artifact) => (
        (target.kind === 'goal' ? artifact.goalId : artifact.taskId) === target.id))
    : []
  const [active, setActive] = useState<string | null>(null)
  const [composing, setComposing] = useState(false)
  const [title, setTitle] = useState('')
  const [body, setBody] = useState('')
  const [attachments, setAttachments] = useState<readonly ComposerAttachmentItem[]>([])
  const [problem, setProblem] = useState<string | null>(null)
  const [publication, setPublication] = useState<Publication>('idle')
  const submitting = useRef(false)
  const currentAttachments = useRef(attachments)
  currentAttachments.current = attachments
  const titleId = useId()
  const bodyId = useId()
  useEffect(() => {
    if (readable) void readPublishedArtifactsList('mount')
  }, [readable, epoch])
  useFollowedReads(MATERIAL_READS, () => { void readPublishedArtifactsList('sse') })
  useEffect(() => () => revokeComposerPreviews(currentAttachments.current), [])

  if (!readable) return null
  const publishing = publication === 'publishing'
  const canPublish = writable && publication === 'idle' && !attachmentsBlockSend(attachments)
    && (body.trim() !== '' || attachments.length > 0)
  const opened = linked.find((artifact) => artifact.id === active) ?? linked[0]

  function closeComposer() {
    revokeComposerPreviews(currentAttachments.current)
    setAttachments([])
    setBody('')
    setTitle('')
    setProblem(null)
    setPublication('idle')
    setComposing(false)
  }

  function refreshCatalog() {
    resourceCache.invalidateKey(PUBLISHED_ARTIFACTS_LIST_KEY)
    void readPublishedArtifactsList('manual')
  }

  function showPublished(id: string) {
    setActive(id)
    closeComposer()
    refreshCatalog()
  }

  async function save(event: ReactSubmitEvent) {
    event.preventDefault()
    if (!canPublish || submitting.current || !isEpochCurrent(epoch)) return
    const refs = readyAttachmentsOf(attachments)
    const media = refs.flatMap((ref) => {
      const id = extractAttachmentIdFromPath(ref.url)
      return id ? [`![${markdownLabel(ref.filename ?? '첨부 자료')}](${attachmentUrlForId(id)})`] : []
    })
    if (media.length !== attachments.length) {
      setProblem('첨부 저장 응답에 올바른 파일 ID가 없습니다. 파일을 다시 선택해 주세요.')
      return
    }
    const content = [body.trim(), ...media].filter(Boolean).join('\n\n')
    const name = title.trim() || refs[0]?.filename || '자료'
    submitting.current = true
    setPublication('publishing')
    setProblem(null)
    let state: Publication = 'idle'
    let workspace: ArtifactWorkspace | undefined
    const linkedToTarget = (artifact: { goal_id: string | null; task_id: string | null }) => (
      target.kind === 'goal' ? artifact.goal_id : artifact.task_id) === target.id
    try {
      const snapshot = await readWorkspacePrecondition()
      if (!isEpochCurrent(epoch) || !canManageWorkspaceContent(authSession.peek())) return
      if (!snapshot.ok) {
        setProblem(snapshot.error.message)
        return
      }
      workspace = { basePath: snapshot.value.base_path, mascRoot: snapshot.value.masc_root }
      const result = await publishArtifact({
        title: name,
        summary: name,
        format: 'markdown',
        content,
        ...(target.kind === 'goal' ? { goal_id: target.id } : { task_id: target.id }),
      }, workspace)
      if (!isEpochCurrent(epoch)) return
      if (!linkedToTarget(result.artifact)) throw new Error('Unconfirmed material association')
      showPublished(result.artifact.id)
    } catch (error) {
      if (!isEpochCurrent(epoch)) return
      if (!workspace) {
        setProblem('작업 공간을 확인하지 못했습니다. 연결을 확인해 주세요.')
        return
      }
      const refusal = isRecord(error) ? error : undefined
      const status = asSafeInt(refusal?.status)
      if (status !== null && status >= 400 && status < 500) {
        setProblem(typeof refusal?.message === 'string' ? refusal.message : '서버가 자료 등록을 거절했습니다.')
        return
      }
      state = 'unconfirmed'
      const receipt = refusal?.code === 'artifact_commit_uncertain' && isRecord(refusal.body) ? refusal.body : null
      const revision = asSafeInt(receipt?.revision)
      if (isValidPublishedArtifactId(receipt?.id) && revision !== null && revision > 0) {
        const doc = await fetchPublishedArtifact(receipt.id, String(revision), undefined, workspace).catch(() => null)
        if (!isEpochCurrent(epoch)) return
        if (doc && linkedToTarget(doc.artifact) && doc.artifact.title === name && doc.content === content) {
          state = 'idle'
          showPublished(doc.artifact.id)
          return
        }
      }
      setProblem('등록 결과를 확인하지 못했습니다. 자료 목록으로 돌아가 작성한 자료가 있는지 확인해 주세요.')
      refreshCatalog()
    } finally {
      submitting.current = false
      if (isEpochCurrent(epoch)) setPublication(state)
    }
  }

  return html`
    <section className="wk-section work-materials" aria-label="자료">
      <div className="work-materials-header">
        <h3 className="wk-section-title">자료</h3>
        ${writable && !composing && html`
          <button type="button" className="btn-ghost" onClick=${() => setComposing(true)}>자료 추가</button>
        `}
      </div>
      ${composing && writable && html`
        <form className="work-material-form" onSubmit=${save}>
          <label htmlFor=${titleId}>제목</label>
          <input id=${titleId} value=${title} onInput=${(e: SyntheticEvent) => setTitle((e.target as HTMLInputElement).value)} disabled=${publication !== 'idle'} />
          <label htmlFor=${bodyId}>내용</label>
          <textarea id=${bodyId} value=${body} rows="3" placeholder="설명이나 링크를 넣을 수 있습니다"
            onInput=${(e: SyntheticEvent) => setBody((e.target as HTMLTextAreaElement).value)}
            onKeyDown=${(e: ReactKeyboardEvent<HTMLTextAreaElement>) => {
              if (isImeComposing(e) || e.repeat || !(e.metaKey || e.ctrlKey) || e.key !== 'Enter') return
              if (!canPublish || publication !== 'idle') return
              e.preventDefault()
              e.currentTarget.form?.requestSubmit()
            }} disabled=${publication !== 'idle'} />
          <${AttachmentComposer} items=${attachments} onChange=${setAttachments} disabled=${publication !== 'idle'}
            triggerLabel="이미지·파일 첨부" onError=${setProblem} />
          ${problem && html`<div className="wk-notice wk-notice--warn" role="alert">${problem}</div>`}
          <div className="work-material-actions">
            <button type="button" className="wk-btn" disabled=${publishing} onClick=${closeComposer}>${publication === 'unconfirmed' ? '자료 목록 보기' : '취소'}</button>
            ${publication !== 'unconfirmed' && html`
              <button type="submit" className="btn-primary" disabled=${!canPublish}>${publishing ? '등록 중…' : '자료 등록'}</button>
            `}
          </div>
        </form>
      `}
      ${observation.kind === 'value' && linked.length === 0 && !composing && html`<p className="wk-muted-sm">연결된 자료가 없습니다.</p>`}
      ${linked.length > 0 && html`
        <div className="work-material-tabs" aria-label="연결된 자료">
          ${linked.map((artifact) => html`
            <button key=${artifact.id} type="button" className="wk-btn" aria-pressed=${artifact.id === opened?.id}
              onClick=${() => setActive(artifact.id)}>${artifact.title}</button>
          `)}
        </div>
        ${opened && html`<${MaterialPreview} key=${`${epoch}:${opened.id}:${opened.revision}`}
          artifact=${opened} onNavigate=${onNavigate} />`}
      `}
      <${ReadState} reads=${[{ label: '자료', observation, late }]} onReread=${() => readPublishedArtifactsList('manual')} />
    </section>
  `
}
