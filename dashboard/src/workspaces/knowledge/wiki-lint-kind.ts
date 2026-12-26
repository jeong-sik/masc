import type { WikiLintKind } from '../../__generated__/WikiPageDetail_page.graphql'

const WIKI_LINT_KIND_LABELS = {
  BROKEN_LINK: '깨진 링크',
  UNSUPPORTED_LINK: '지원하지 않는 링크',
  BROKEN_MEDIA_EMBED: '없는 이미지 임베드',
  BROKEN_WIKI_EMBED: '없는 문서 임베드',
  BROKEN_ARTIFACT_EMBED: '없는 산출물 임베드',
  INVALID_EMBED: '잘못 쓴 임베드',
  UNSUPPORTED_EMBED: '지원하지 않는 임베드',
  ORPHAN: '고아 문서',
  ORPHAN_UNCONFIRMED: '고아 후보',
  MISSING_SOURCES: '본문에 참고 자료 없음',
  HEARSAY_ONLY: '들은 말(said:)만 출처로 있음',
  UNREADABLE_PAGE: '읽을 수 없는 문서',
  REVISION_LOG_GAP: '로그 리비전이 문서보다 앞섬',
  REVISION_LOG_HOLE: '로그에 빠진 리비전',
} as const satisfies Record<Exclude<WikiLintKind, '%future added value'>, string>

function isNamed(kind: string): kind is keyof typeof WIKI_LINT_KIND_LABELS {
  return Object.hasOwn(WIKI_LINT_KIND_LABELS, kind)
}

/** The Korean name of a lint kind. A kind this table does not know is shown
 *  as the server wrote it, so a new kind reads as itself rather than as
 *  another kind's name. */
export function wikiLintKindLabel(kind: WikiLintKind): string {
  return isNamed(kind) ? WIKI_LINT_KIND_LABELS[kind] : kind
}

export function wikiLintKindTone(kind: WikiLintKind): 'info' | 'warn' {
  return kind === 'UNSUPPORTED_LINK' || kind === 'ORPHAN_UNCONFIRMED' ? 'info' : 'warn'
}
