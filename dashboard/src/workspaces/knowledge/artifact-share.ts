/**
 * External sharing of one published artifact: the badge, the Admin toggle and the link.
 *
 * The server holds the state. A change reads the latest revision and share version
 * right before it is sent, and what is shown afterwards is what the server answered.
 * Nothing is sent a second time on its own.
 */

import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import {
  fetchPublishedArtifact,
  fetchWorkspacePublishedArtifact,
  setPublishedArtifactShared,
} from '../../api/published-artifacts'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { uuidV7 } from '../../lib/uuid'
import { pushShellToast } from '../../shell/shell-state'
import { readWorkspacePrecondition } from '../work/types'
import type { ArtifactRevisionRef, ArtifactShareSnapshot } from './types'

export type ArtifactShareOutcome =
  | { readonly kind: 'applied' | 'conflict' | 'unchanged'; readonly current: ArtifactShareSnapshot }
  /** A revision newer than the page has read exists, so nothing was sent. */
  | { readonly kind: 'newer_revision' }

/** The link a reader without an account uses. It answers the document as JSON. */
export function artifactShareUrl(id: string, origin: string = window.location.origin): string {
  return new URL(resolveWorkspaceUrl(`/api/v1/published-artifacts/${encodeURIComponent(id)}`), origin).href
}

export async function changeArtifactShare(
  id: string,
  latestShown: ArtifactRevisionRef,
  shared: boolean,
): Promise<ArtifactShareOutcome> {
  const precondition = await readWorkspacePrecondition()
  if (!precondition.ok) throw new Error(precondition.error.message)
  const workspace = { basePath: precondition.value.base_path, mascRoot: precondition.value.masc_root }
  const latest = await fetchWorkspacePublishedArtifact(id, undefined, workspace)
  if (latest.shared === undefined || latest.share_version === undefined) {
    throw new Error('서버가 이 문서의 공유 상태를 알려 주지 않았습니다.')
  }
  if (latest.shared === shared) {
    return { kind: 'unchanged', current: { shared: latest.shared, version: latest.share_version } }
  }
  const sha256 = latest.artifact.body._blob.sha256
  // Sharing covers every revision, so turning it on stops when one was published after the page read the document.
  if (shared && (latest.artifact.revision !== latestShown.revision || sha256 !== latestShown.sha256)) {
    return { kind: 'newer_revision' }
  }
  const result = await setPublishedArtifactShared({
    id,
    shared,
    operationId: uuidV7(),
    expectedVersion: latest.share_version,
    expectedArtifactRevision: latest.artifact.revision,
    expectedArtifactSha256: sha256,
  }, workspace)
  return { kind: result.receipt.outcome, current: result.current }
}

async function readArtifactShare(id: string): Promise<ArtifactShareSnapshot | 'unknown'> {
  try {
    const doc = await fetchPublishedArtifact(id, undefined)
    return doc.shared === undefined || doc.share_version === undefined
      ? 'unknown'
      : { shared: doc.shared, version: doc.share_version }
  } catch {
    return 'unknown'
  }
}

function outcomeNotice(kind: 'applied' | 'conflict' | 'unchanged', shared: boolean): {
  readonly message: string
  readonly tone: 'success' | 'warning'
} {
  if (kind === 'conflict') {
    return { message: '다른 변경이 먼저 적용되어 요청을 적용하지 않았습니다.', tone: 'warning' }
  }
  if (shared) {
    return { message: '외부 공유가 켜져 있습니다. 링크를 아는 사람은 로그인 없이 읽습니다.', tone: 'success' }
  }
  return { message: '외부 공유가 꺼져 있습니다.', tone: 'success' }
}

export function ArtifactShareControl(props: {
  readonly artifactId: string
  readonly latestShown: ArtifactRevisionRef | null
  readonly initial: ArtifactShareSnapshot
  readonly canManage: boolean
  readonly onNewerRevision: () => void
}) {
  const [share, setShare] = useState<ArtifactShareSnapshot | 'unknown'>(props.initial)
  const [busy, setBusy] = useState(false)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])
  const shared = share !== 'unknown' && share.shared

  const toggle = async () => {
    if (!props.latestShown || share === 'unknown') return
    const epoch = currentSessionEpoch()
    const current = () => mounted.current && isEpochCurrent(epoch)
    setBusy(true)
    try {
      const outcome = await changeArtifactShare(props.artifactId, props.latestShown, !share.shared)
      if (!current()) return
      if (outcome.kind === 'newer_revision') {
        pushShellToast('새 버전이 올라와서 공유를 켜지 않았습니다. 새 버전을 확인한 뒤 다시 눌러 주세요.', 'warning')
        props.onNewerRevision()
        return
      }
      setShare(outcome.current)
      const notice = outcomeNotice(outcome.kind, outcome.current.shared)
      pushShellToast(notice.message, notice.tone)
    } catch (error) {
      if (!current()) return
      pushShellToast(error instanceof Error ? error.message : '외부 공유를 바꾸지 못했습니다.', 'error')
      // The request may have reached the server, so show what it holds now.
      const now = await readArtifactShare(props.artifactId)
      if (current()) setShare(now)
    } finally {
      if (mounted.current) setBusy(false)
    }
  }

  const copyLink = async () => {
    const copied = await copyToClipboard(artifactShareUrl(props.artifactId))
    if (!mounted.current) return
    pushShellToast(
      copied ? '공유 링크 복사됨 (JSON 으로 열립니다)' : '클립보드 복사를 지원하지 않는 환경입니다.',
      copied ? 'success' : 'warning',
    )
  }

  return html`
    ${share === 'unknown' && html`
      <span class="kn-badge kn-badge--warn" data-testid="artifact-share-unknown">공유 상태 미확인</span>
    `}
    ${shared && html`<span class="kn-badge kn-badge--warn" data-testid="artifact-share-badge">외부 공유 중</span>`}
    ${props.canManage && share !== 'unknown' && html`
      <button
        type="button"
        class="btn-ghost"
        data-testid="artifact-share-toggle"
        aria-pressed=${shared ? 'true' : 'false'}
        disabled=${busy || props.latestShown === null}
        title="켜면 링크를 아는 사람이 로그인 없이 이 문서의 모든 버전을 JSON 으로 읽습니다."
        onClick=${() => void toggle()}
      >
        ${busy ? '공유 변경 중…' : shared ? '외부 공유 끄기' : '외부 공유 켜기'}
      </button>
    `}
    ${shared && html`
      <button type="button" class="btn-ghost" data-testid="artifact-share-copy" onClick=${() => void copyLink()}>
        공유 링크 복사
      </button>
    `}
  `
}
