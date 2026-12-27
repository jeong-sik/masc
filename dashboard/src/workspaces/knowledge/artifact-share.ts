/**
 * External sharing of one published artifact: the badge, the Admin toggle and the link.
 *
 * The server holds the state. A change reads the latest revision and share version
 * right before it is sent, and what is shown afterwards is what the server answered.
 * Nothing is sent a second time on its own.
 */

import { html } from '../../lib/html'
import { tCommon } from '../../lib/copy'
import { useEffect, useRef } from 'react'
import { isLoopbackHostname } from '../../api/core'
import {
  fetchPublishedArtifactGql,
  fetchWorkspacePublishedArtifact,
  setPublishedArtifactShared,
} from '../../api/published-artifacts'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { uuidV7 } from '../../lib/uuid'
import { pushShellToast } from '../../shell/shell-state'
import { readWorkspacePrecondition } from '../work/types'
import { artifactReaderPath, documentShare, shareSnapshot } from './artifact-share-state'
import type { ArtifactRevisionRef, ArtifactShareSnapshot, ArtifactShareState } from './types'

export type ArtifactShareOutcome =
  | { readonly kind: 'applied' | 'unchanged'; readonly current: ArtifactShareSnapshot }
  /** The server refused: the share state moved, or a revision was published between the read and the send. */
  | { readonly kind: 'conflict'; readonly current: ArtifactShareSnapshot; readonly publicationMoved: boolean }
  /** A revision newer than the page has read exists, so nothing was sent. */
  | { readonly kind: 'newer_revision' }

/**
 * What a reader of the link gets. The server keeps the share on when a revision is published later,
 * so it covers versions that do not exist yet.
 */
const REACH_OF_A_SHARE =
  '링크를 아는 사람은 로그인 없이, 지금 있는 모든 버전과 앞으로 올라오는 버전을 읽을 수 있습니다.'

const NEWER_REVISION_ON = '새 버전이 올라와서 공유를 켜지 않았습니다. 다시 누르면 새 버전도 함께 공개됩니다.'
const NEWER_REVISION_OFF = '새 버전이 올라와서 공유를 끄지 않았습니다. 다시 누르면 끕니다.'
const CHANGE_UNCONFIRMED = '공유 변경 결과를 확인하지 못했습니다. 서버의 현재 상태를 다시 읽습니다.'

/** A refusal this module words for the reader. Any other failure is a transport detail, which goes to the console. */
class ShareNotSent extends Error {}

/** A link on such a host opens only on the computer that copied it. */
export function opensOnlyOnThisComputer(hostname: string): boolean {
  return isLoopbackHostname(hostname) || hostname.endsWith('.localhost')
}

/** The link a reader without an account uses. It opens the rendered document. */
export function artifactShareUrl(id: string, origin: string = window.location.origin): string {
  return new URL(resolveWorkspaceUrl(artifactReaderPath(id)), origin).href
}

export async function changeArtifactShare(
  id: string,
  latestShown: ArtifactRevisionRef | null,
  shared: boolean,
  epoch: number,
): Promise<ArtifactShareOutcome> {
  const precondition = await readWorkspacePrecondition()
  if (!precondition.ok) throw new Error(precondition.error.message)
  const workspace = { basePath: precondition.value.base_path, mascRoot: precondition.value.masc_root }
  const latest = await fetchWorkspacePublishedArtifact(id, undefined, workspace)
  if (latest.shared === undefined || latest.share_version === undefined) {
    throw new ShareNotSent('서버가 이 문서의 공유 상태를 알려 주지 않았습니다.')
  }
  if (latest.shared === shared) {
    return { kind: 'unchanged', current: shareSnapshot(id, latest.shared, latest.share_version, latest.share_url) }
  }
  const sha256 = latest.artifact.body._blob.sha256
  if (shared) {
    if (latestShown === null) throw new ShareNotSent('이 문서의 본문 해시를 읽지 못해 공유를 켜지 않았습니다.')
    // Sharing covers every revision, so turning it on stops when one was published after the page read the document.
    if (latest.artifact.revision !== latestShown.revision || sha256 !== latestShown.sha256) {
      return { kind: 'newer_revision' }
    }
  }
  // The reads took time. A click made under a session that is gone must not go out under the one that replaced it.
  if (!isEpochCurrent(epoch)) throw new Error('로그인 상태가 바뀌어 공유 변경을 보내지 않았습니다.')
  const result = await setPublishedArtifactShared({
    id,
    shared,
    operationId: uuidV7(),
    expectedVersion: latest.share_version,
    expectedArtifactRevision: latest.artifact.revision,
    expectedArtifactSha256: sha256,
  }, workspace)
  const current = shareSnapshot(id, result.current.shared, result.current.version, result.current_share_url)
  return result.receipt.outcome === 'conflict'
    ? { kind: 'conflict', current, publicationMoved: !result.receipt.publication_matches }
    : { kind: 'applied', current }
}

async function readArtifactShare(id: string): Promise<ArtifactShareState> {
  try {
    // A POST may have committed despite a lost reply. This read must not
    // join a request made before the POST, even when both ask for latest.
    const result = await fetchPublishedArtifactGql(id, undefined, { noStore: true })
    if (!result.ok || result.value.publishedArtifact?.artifactId !== id) return 'unknown'
    return documentShare(id, result.value)
  } catch {
    return 'unknown'
  }
}

function outcomeNotice(
  outcome: Exclude<ArtifactShareOutcome, { kind: 'newer_revision' }>,
  turningOn: boolean,
): {
  readonly message: string
  readonly tone: 'success' | 'warning'
} {
  if (outcome.kind === 'conflict') {
    if (!outcome.publicationMoved) {
      return { message: '다른 변경이 먼저 적용되어 요청을 적용하지 않았습니다.', tone: 'warning' }
    }
    return { message: turningOn ? NEWER_REVISION_ON : NEWER_REVISION_OFF, tone: 'warning' }
  }
  if (outcome.current.shared !== turningOn) {
    return { message: '요청을 적용한 뒤 공유 상태가 다시 바뀌었습니다.', tone: 'warning' }
  }
  if (outcome.kind === 'unchanged') {
    return { message: '이미 요청한 상태여서 공유 설정을 바꾸지 않았습니다.', tone: 'success' }
  }
  return turningOn
    ? { message: `공유 켜기 요청을 적용했습니다. ${REACH_OF_A_SHARE}`, tone: 'success' }
    : { message: '공유 끄기 요청을 적용했습니다.', tone: 'success' }
}

export function ArtifactShareControl(props: {
  readonly artifactId: string
  readonly latestShown: ArtifactRevisionRef | null
  /**
   * What the server last said, `'unknown'` when it did not say. The page holds it, not the control:
   * the draft editor takes this control's place while it is open, and the control that comes back
   * must show what the server holds, not what the page read before the change.
   */
  readonly share: ArtifactShareState
  readonly canManage: boolean
  /** A revision switch remounts the control while the publication is still changing. */
  readonly busy: boolean
  readonly onBusy: (artifactId: string, busy: boolean) => void
  /**
   * The control learned the server's state, from an answer or a read. The page keeps it for the control that
   * is drawn next, if it still shows that artifact. The control reports also after it is gone.
   */
  readonly onShare: (artifactId: string, share: ArtifactShareState) => void
  /**
   * The page's own copy of the document may be older than the server's: read it again. The control
   * calls this also after it is gone, when it can no longer show what the server answered.
   */
  readonly onReread: (artifactId: string) => void
}) {
  const share = props.share
  const busy = props.busy
  const setBusy = (value: boolean) => props.onBusy(props.artifactId, value)
  // Two clicks can arrive before the render that disables the button.
  const inFlight = useRef(false)
  const mounted = useRef(true)
  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])
  const shared = share !== 'unknown' && share.shared

  const toggle = async () => {
    if (busy || inFlight.current || share === 'unknown') return
    const turningOn = !share.shared
    const epoch = currentSessionEpoch()
    const sameSession = () => isEpochCurrent(epoch)
    const noticeFor = (message: string) => mounted.current ? message : `${props.artifactId} · ${message}`
    inFlight.current = true
    setBusy(true)
    let reread = false
    try {
      const outcome = await changeArtifactShare(props.artifactId, props.latestShown, turningOn, epoch)
      if (!sameSession()) return
      if (outcome.kind === 'newer_revision') {
        reread = true
        pushShellToast(noticeFor(NEWER_REVISION_ON), 'warning')
        return
      }
      reread = outcome.kind === 'conflict'
      props.onShare(props.artifactId, outcome.current)
      const notice = outcomeNotice(outcome, turningOn)
      pushShellToast(noticeFor(notice.message), notice.tone)
    } catch (error) {
      if (!sameSession()) return
      if (error instanceof ShareNotSent) {
        pushShellToast(noticeFor(error.message), 'error')
      } else {
        // A transport error names the request and its status. The reader gets what to expect next.
        console.warn('[artifact-share] the change could not be confirmed', error)
        pushShellToast(noticeFor(CHANGE_UNCONFIRMED), 'error')
      }
      // The request may have reached the server, so show what it holds now.
      const now = await readArtifactShare(props.artifactId)
      if (sameSession()) props.onShare(props.artifactId, now)
    } finally {
      inFlight.current = false
      setBusy(false)
      // Gone before the answer came: the page may show the document as it was before the change.
      if (!mounted.current && sameSession()) reread = true
      if (reread) props.onReread(props.artifactId)
    }
  }

  const recheck = async () => {
    if (busy || inFlight.current) return
    const epoch = currentSessionEpoch()
    inFlight.current = true
    setBusy(true)
    const now = await readArtifactShare(props.artifactId)
    inFlight.current = false
    setBusy(false)
    if (!isEpochCurrent(epoch)) return
    props.onShare(props.artifactId, now)
  }

  const copyLink = async () => {
    if (busy || inFlight.current || share === 'unknown' || !share.shared || share.reader === 'invalid') return
    const epoch = currentSessionEpoch()
    const href = share.reader === 'workspace' ? artifactShareUrl(props.artifactId) : share.reader.href
    const copied = await copyToClipboard(href)
    if (!mounted.current || !isEpochCurrent(epoch)) return
    if (!copied) {
      pushShellToast(tCommon('clipboardUnsupported'), 'warning')
    } else if (opensOnlyOnThisComputer(new URL(href).hostname)) {
      pushShellToast('공유 링크를 복사했습니다. 이 주소는 이 컴퓨터에서만 열립니다. 바깥 사람에게는 바깥에서 열리는 주소로 바꿔 보내세요.', 'warning')
    } else {
      pushShellToast('공유 링크를 복사했습니다.', 'success')
    }
  }

  return html`
    ${share === 'unknown' && html`
      <span className="kn-badge kn-badge--warn" data-testid="artifact-share-unknown">공유 상태 미확인</span>
      <button
        type="button"
        className="btn-ghost"
        data-testid="artifact-share-recheck"
        disabled=${busy}
        onClick=${() => void recheck()}
      >
        다시 확인
      </button>
    `}
    ${shared && html`
      <span className="kn-badge kn-badge--warn" data-testid="artifact-share-badge" title=${REACH_OF_A_SHARE}>
        외부 공유 중 · 새 버전도 바로 공개
      </span>
    `}
    ${props.canManage && share !== 'unknown' && html`
      <button
        type="button"
        className="btn-ghost"
        data-testid="artifact-share-toggle"
        aria-pressed=${shared ? 'true' : 'false'}
        disabled=${busy || (!shared && props.latestShown === null)}
        title=${shared ? '끄면 링크만으로는 읽지 못합니다.' : `켜면 ${REACH_OF_A_SHARE}`}
        onClick=${() => void toggle()}
      >
        ${busy ? '공유 변경 중…' : shared ? '외부 공유 끄기' : '외부 공유 켜기'}
      </button>
    `}
    ${shared && (share.reader === 'invalid'
      ? html`<span className="kn-badge kn-badge--warn" role="status">이 문서의 공유 주소를 확인할 수 없습니다.</span>`
      : html`
        <button type="button" className="btn-ghost" data-testid="artifact-share-copy"
          disabled=${busy} onClick=${() => void copyLink()}>
          공유 링크 복사
        </button>
      `)}
  `
}
