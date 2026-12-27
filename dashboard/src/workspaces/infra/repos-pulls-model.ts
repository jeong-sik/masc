/**
 * Infra > Repos: the words the open pull requests of a repository are shown
 * with, and what counts as needing a hand.
 */

import type {
  PullCheckState,
  PullHeadReview,
  PullMergeable,
  PullReviewState,
  ReposPulls_repository$data,
} from '../../__generated__/ReposPulls_repository.graphql'
import type { ReposPulls_reading$data } from '../../__generated__/ReposPulls_reading.graphql'
import { unnamedWord, type RankedFact } from './repos-model'

type PullsReader = ReposPulls_reading$data['reader']
type TokenFileError = Extract<PullsReader, { readonly __typename: 'PullsReaderTokenUnreadable' }>['error']
type PullsFailure =
  Extract<ReposPulls_repository$data['pulls'], { readonly __typename: 'PullsFailed' }>['failure']

/** What a pull request is waiting for. The table and the list select these. */
export interface PullStates {
  readonly draft: boolean
  readonly checks: PullCheckState
  readonly review: PullReviewState
  readonly mergeable: PullMergeable
  readonly headReview: PullHeadReview
  readonly headApproved: boolean | null | undefined
}

/** Why the server reads no pull request at all. Null while it can. */
export function pullReaderSentence(reader: PullsReader): string | null {
  switch (reader.__typename) {
    case 'PullsReaderReady': return null
    case 'PullsReaderNotDeclared': return 'PR을 읽을 GitHub 토큰 파일이 정해져 있지 않습니다. runtime.toml의 [repositories] github_token_file에 파일 경로를 적으세요.'
    case 'PullsReaderDeclarationInvalid': return `runtime.toml의 [repositories] 설정을 읽지 못했습니다: ${reader.reason}`
    case 'PullsReaderTokenUnreadable': return `GitHub 토큰 파일을 읽지 못했습니다: ${tokenFileErrorSentence(reader.error)}`
    default: return unnamedAnswer(reader.__typename)
  }
}

function tokenFileErrorSentence(error: TokenFileError): string {
  switch (error) {
    case 'RELATIVE_PATH': return '경로가 절대 경로가 아닙니다.'
    case 'NOT_AN_OWNED_REGULAR_FILE': return '서버 사용자가 열 수 있는 일반 파일이 아닙니다. 링크나 폴더이거나, 읽는 동안 바뀌었습니다.'
    case 'MISSING': return '파일이 없습니다.'
    case 'NOT_PRIVATE': return '서버 사용자의 파일이 아니거나, 그룹이나 다른 사용자에게 권한이 있습니다. 권한을 600으로 두세요.'
    case 'EMPTY': return '파일이 비어 있습니다.'
    case 'CONTROL_CHARACTER': return '토큰 안에 줄바꿈이나 다른 제어 문자가 있습니다.'
    case 'JSON_DOCUMENT': return '토큰 하나가 아니라 JSON 문서가 들어 있습니다.'
    default: return unnamedAnswer(error)
  }
}

export function pullFailureSentence(failure: PullsFailure): string {
  switch (failure.__typename) {
    case 'PullsRepositoryNotVisible': return '이 토큰으로는 저장소가 보이지 않습니다.'
    case 'PullsTokenRejected': return 'GitHub가 토큰을 거절했습니다.'
    case 'PullsRateLimited': return 'GitHub 요청 한도에 걸렸습니다.'
    case 'PullsForbidden': return `GitHub가 요청을 막았습니다(HTTP ${failure.status}).`
    case 'PullsHttpStatus': return `GitHub가 HTTP ${failure.status} 응답을 보냈습니다.`
    case 'PullsGraphqlErrors': return `GitHub가 오류로 답했습니다: ${failure.messages.join(' / ')}`
    case 'PullsTransportFailed': return `GitHub에 연결하지 못했습니다: ${failure.message}`
    case 'PullsResponseUnreadable': return `GitHub 응답을 읽지 못했습니다: ${failure.message}`
    default: return unnamedAnswer(failure.__typename)
  }
}

/** An answer this build does not know: the server is newer than the page. */
export function unnamedAnswer(name: '%other' | '%future added value'): string {
  return `알 수 없는 응답입니다 (${name}). 페이지를 새로고침하세요.`
}

// Only a state someone has to act on (`warn`, `bad`) is drawn as a chip. `ok`
// is coloured text, and the expected or still-moving states are plain text.
export function checksFact(checks: PullCheckState): RankedFact {
  switch (checks) {
    case 'FAILING': return { text: '실패', tone: 'bad', rank: 0 }
    case 'RUNNING': return { text: '도는 중', tone: 'info', rank: 2 }
    case 'NONE': return { text: '없음', tone: 'neutral', rank: 3 }
    case 'PASSING': return { text: '통과', tone: 'neutral', rank: 4 }
    default: return unnamedWord(checks)
  }
}

export function reviewFact(review: PullReviewState): RankedFact {
  switch (review) {
    case 'CHANGES_REQUESTED': return { text: '변경 요청', tone: 'warn', rank: 0 }
    case 'WAITING': return { text: '대기', tone: 'neutral', rank: 2 }
    case 'NONE': return { text: '요청 없음', tone: 'neutral', rank: 3 }
    case 'APPROVED': return { text: '승인', tone: 'ok', rank: 4 }
    default: return unnamedWord(review)
  }
}

export function mergeableFact(mergeable: PullMergeable): RankedFact {
  switch (mergeable) {
    case 'CONFLICTING': return { text: '충돌', tone: 'bad', rank: 0 }
    case 'UNKNOWN': return { text: '미확인', tone: 'neutral', rank: 2 }
    case 'MERGEABLE': return { text: '가능', tone: 'neutral', rank: 3 }
    default: return unnamedWord(mergeable)
  }
}

export interface PullSummary {
  readonly total: number
  readonly conflicting: number
  readonly checksFailing: number
  readonly changesRequested: number
  readonly ready: number
}

/** The branch decision, review activity and a current writer approval are separate facts. */
function isReadyToMerge(pull: PullStates): boolean {
  return !pull.draft
    && pull.checks === 'PASSING'
    && pull.review === 'APPROVED'
    && pull.headReview === 'REVIEWED_ON_HEAD'
    && pull.headApproved === true
    && pull.mergeable === 'MERGEABLE'
}

export function summarizePulls(pulls: readonly PullStates[]): PullSummary {
  const count = (filter: PullFilter) => filterPulls(pulls, filter).length
  return {
    total: pulls.length,
    conflicting: count('conflicting'),
    checksFailing: count('checksFailing'),
    changesRequested: count('changesRequested'),
    ready: count('ready'),
  }
}

export type PullFilter = 'all' | 'conflicting' | 'checksFailing' | 'changesRequested' | 'ready'

export function filterPulls<P extends PullStates>(pulls: readonly P[], filter: PullFilter): readonly P[] {
  switch (filter) {
    case 'all': return pulls
    case 'conflicting': return pulls.filter((pull) => pull.mergeable === 'CONFLICTING')
    case 'checksFailing': return pulls.filter((pull) => pull.checks === 'FAILING')
    case 'changesRequested': return pulls.filter((pull) => pull.review === 'CHANGES_REQUESTED')
    case 'ready': return pulls.filter(isReadyToMerge)
  }
}

export function pullUrl(slug: string, number: number): string {
  return `https://github.com/${slug}/pull/${number}`
}
