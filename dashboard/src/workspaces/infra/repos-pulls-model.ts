/**
 * Infra > Repos: the GitHub pull request snapshot
 * (Query.repositoryPulls) and the words its states are shown with.
 */

import { type Fact } from './repos-model'

export type PullChecks = 'passing' | 'failing' | 'running' | 'none'
export type PullReview = 'approved' | 'changes_requested' | 'waiting' | 'none'
export type PullMergeable = 'mergeable' | 'conflicting' | 'unknown'
export type PullHeadReview = 'reviewed_on_head' | 'not_reviewed_on_head' | 'review_history_incomplete' | 'unknown'

export interface RepoPull {
  readonly number: number
  readonly draft: boolean
  readonly checks: PullChecks
  readonly review: PullReview
  readonly mergeable: PullMergeable
  readonly headReview: PullHeadReview
  readonly author: string | null
  readonly keeper: string | null
  readonly title: string | null
}

export type PullFailure =
  | { readonly kind: 'repository_not_visible' }
  | { readonly kind: 'token_rejected' }
  | { readonly kind: 'rate_limited'; readonly resetAt: number | null }
  | { readonly kind: 'forbidden'; readonly status: number }
  | { readonly kind: 'http_status'; readonly status: number }
  | { readonly kind: 'graphql_errors'; readonly messages: readonly string[] }
  | { readonly kind: 'transport_failed'; readonly message: string }
  | { readonly kind: 'response_unreadable'; readonly message: string }

export type RepoPullsState =
  | { readonly kind: 'not_read' }
  | { readonly kind: 'not_github' }
  | { readonly kind: 'read'; readonly observedAt: number; readonly pulls: readonly RepoPull[]; readonly unreadable: number }
  | { readonly kind: 'failed'; readonly observedAt: number; readonly failure: PullFailure }

/** The credential-file check the server's GitHub token file failed. */
export type TokenFileError =
  | 'relative_path'
  | 'not_an_owned_regular_file'
  | 'missing'
  | 'not_private'
  | 'empty'
  | 'control_character'
  | 'json_document'

export type PullReader =
  | { readonly kind: 'not_declared' }
  | { readonly kind: 'declaration_invalid'; readonly reason: string }
  | { readonly kind: 'token_unreadable'; readonly error: TokenFileError }
  | { readonly kind: 'ready' }

export interface RepoPullsEntry {
  readonly slug: string | null
  readonly pulls: RepoPullsState
}

/** Whether the server could match pull request authors to Keepers. When it
 *  could not, every author shows as a GitHub login. */
export type PullKeepers =
  | { readonly kind: 'not_listed' }
  | { readonly kind: 'listed' }
  | { readonly kind: 'list_failed'; readonly reason: string }

export interface PullsSnapshot {
  readonly reader: PullReader
  readonly keepers: PullKeepers
  readonly repositoriesError: string | null
  readonly byRepo: ReadonlyMap<string, RepoPullsEntry>
}

export function pullReaderSentence(reader: PullReader): string | null {
  switch (reader.kind) {
    case 'ready': return null
    case 'not_declared': return 'PR을 읽을 GitHub 토큰 파일이 정해져 있지 않습니다. runtime.toml의 [repositories] github_token_file에 파일 경로를 적으세요.'
    case 'declaration_invalid': return `runtime.toml의 [repositories] 설정을 읽지 못했습니다: ${reader.reason}`
    case 'token_unreadable': return `GitHub 토큰 파일을 읽지 못했습니다: ${tokenFileErrorSentence(reader.error)}`
  }
}

function tokenFileErrorSentence(error: TokenFileError): string {
  switch (error) {
    case 'relative_path': return '경로가 절대 경로가 아닙니다.'
    case 'not_an_owned_regular_file': return '서버 사용자가 열 수 있는 일반 파일이 아닙니다. 링크나 폴더이거나, 읽는 동안 바뀌었습니다.'
    case 'missing': return '파일이 없습니다.'
    case 'not_private': return '서버 사용자의 파일이 아니거나, 그룹이나 다른 사용자에게 권한이 있습니다. 권한을 600으로 두세요.'
    case 'empty': return '파일이 비어 있습니다.'
    case 'control_character': return '토큰 안에 줄바꿈이나 다른 제어 문자가 있습니다.'
    case 'json_document': return '토큰 하나가 아니라 JSON 문서가 들어 있습니다.'
  }
}

export function pullFailureSentence(failure: PullFailure): string {
  switch (failure.kind) {
    case 'repository_not_visible': return '이 토큰으로는 저장소가 보이지 않습니다.'
    case 'token_rejected': return 'GitHub가 토큰을 거절했습니다.'
    case 'rate_limited': return 'GitHub 요청 한도에 걸렸습니다.'
    case 'forbidden': return `GitHub가 요청을 막았습니다(HTTP ${failure.status}).`
    case 'http_status': return `GitHub가 HTTP ${failure.status} 응답을 보냈습니다.`
    case 'graphql_errors': return `GitHub가 오류로 답했습니다: ${failure.messages.join(' / ')}`
    case 'transport_failed': return `GitHub에 연결하지 못했습니다: ${failure.message}`
    case 'response_unreadable': return `GitHub 응답을 읽지 못했습니다: ${failure.message}`
  }
}

// Only a state someone has to act on (`warn`, `bad`) is drawn as a chip. `ok`
// is coloured text, and the expected or still-moving states are plain text.
export const CHECKS_LABEL: Record<PullChecks, Fact> = {
  passing: { text: '통과', tone: 'neutral' },
  failing: { text: '실패', tone: 'bad' },
  running: { text: '도는 중', tone: 'info' },
  none: { text: '없음', tone: 'neutral' },
}

export const REVIEW_LABEL: Record<PullReview, Fact> = {
  approved: { text: '승인', tone: 'ok' },
  changes_requested: { text: '변경 요청', tone: 'warn' },
  waiting: { text: '대기', tone: 'neutral' },
  none: { text: '요청 없음', tone: 'neutral' },
}

export const MERGEABLE_LABEL: Record<PullMergeable, Fact> = {
  mergeable: { text: '가능', tone: 'neutral' },
  conflicting: { text: '충돌', tone: 'bad' },
  unknown: { text: '미확인', tone: 'neutral' },
}

// Sort ranks put the rows an operator has to act on first when a status
// column is sorted ascending.
export const CHECKS_RANK: Record<PullChecks, number> = { failing: 0, running: 1, none: 2, passing: 3 }
export const REVIEW_RANK: Record<PullReview, number> = { changes_requested: 0, waiting: 1, none: 2, approved: 3 }
export const MERGEABLE_RANK: Record<PullMergeable, number> = { conflicting: 0, unknown: 1, mergeable: 2 }

export interface PullSummary {
  readonly total: number
  readonly conflicting: number
  readonly checksFailing: number
  readonly changesRequested: number
  readonly ready: number
}

/** Nothing left to do before a merge: not a draft, checks passing, mergeable,
 *  and approved on the commit that would merge. An approval of an earlier
 *  commit, or a review history that could not be read whole, is not that:
 *  the row says "최신 커밋은 리뷰 전" and the count must not say otherwise. */
function isReadyToMerge(pull: RepoPull): boolean {
  return !pull.draft
    && pull.checks === 'passing'
    && pull.review === 'approved'
    && pull.headReview === 'reviewed_on_head'
    && pull.mergeable === 'mergeable'
}

export function summarizePulls(pulls: readonly RepoPull[]): PullSummary {
  let conflicting = 0
  let checksFailing = 0
  let changesRequested = 0
  let ready = 0
  for (const pull of pulls) {
    if (pull.mergeable === 'conflicting') conflicting += 1
    if (pull.checks === 'failing') checksFailing += 1
    if (pull.review === 'changes_requested') changesRequested += 1
    if (isReadyToMerge(pull)) ready += 1
  }
  return { total: pulls.length, conflicting, checksFailing, changesRequested, ready }
}

export type PullFilter = 'all' | 'conflicting' | 'checksFailing' | 'changesRequested' | 'ready'

/** The same predicates {@link summarizePulls} counts with. */
export function filterPulls(pulls: readonly RepoPull[], filter: PullFilter): readonly RepoPull[] {
  switch (filter) {
    case 'all': return pulls
    case 'conflicting': return pulls.filter((pull) => pull.mergeable === 'conflicting')
    case 'checksFailing': return pulls.filter((pull) => pull.checks === 'failing')
    case 'changesRequested': return pulls.filter((pull) => pull.review === 'changes_requested')
    case 'ready': return pulls.filter(isReadyToMerge)
  }
}

export function pullUrl(slug: string, number: number): string {
  return `https://github.com/${slug}/pull/${number}`
}
