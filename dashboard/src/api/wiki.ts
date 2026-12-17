import type { WikiPageDetail_inline$data } from '../__generated__/WikiPageDetail_inline.graphql'
import type { WikiLintFinding, WikiSource } from '../workspaces/knowledge/types'

type RelayWikiSource = WikiPageDetail_inline$data['source']
type RelayWikiLintKind = WikiPageDetail_inline$data['detail']['lintFindings'][number]['kind']
type RelayWikiLintFinding = WikiPageDetail_inline$data['detail']['lintFindings'][number]

export function mapWikiSource(value: RelayWikiSource): WikiSource {
  switch (value) {
    case 'DIRECT_EXPERIENCE': return 'direct_experience'
    case 'RESEARCH': return 'research'
    case 'EXPERIMENT': return 'experiment'
    case 'OBSERVATION': return 'observation'
    default: {
      const unnamed: '%future added value' = value
      throw new Error(`알 수 없는 Wiki 출처 값입니다: ${String(unnamed)}`)
    }
  }
}

function mapWikiLintKind(kind: RelayWikiLintKind): string {
  switch (kind) {
    case 'BROKEN_LINK': return 'broken_link'
    case 'UNSUPPORTED_LINK': return 'unsupported_link'
    case 'BROKEN_MEDIA_EMBED': return 'broken_media_embed'
    case 'BROKEN_WIKI_EMBED': return 'broken_wiki_embed'
    case 'BROKEN_ARTIFACT_EMBED': return 'broken_artifact_embed'
    case 'INVALID_EMBED': return 'invalid_embed'
    case 'UNSUPPORTED_EMBED': return 'unsupported_embed'
    case 'ORPHAN': return 'orphan'
    case 'ORPHAN_UNCONFIRMED': return 'orphan_unconfirmed'
    case 'MISSING_SOURCES': return 'missing_sources'
    case 'HEARSAY_ONLY': return 'hearsay_only'
    case 'UNREADABLE_PAGE': return 'unreadable_page'
    case 'REVISION_LOG_GAP': return 'revision_log_gap'
    case 'REVISION_LOG_HOLE': return 'revision_log_hole'
    default: {
      const unnamed: '%future added value' = kind
      return String(unnamed).toLowerCase()
    }
  }
}

export function mapWikiLintFinding(finding: RelayWikiLintFinding): WikiLintFinding {
  return {
    kind: mapWikiLintKind(finding.kind),
    subject: finding.subject,
    ...(finding.page != null ? { page: finding.page } : {}),
    ...(finding.file != null ? { file: finding.file } : {}),
    ...(finding.line != null ? { line: finding.line } : {}),
    ...(finding.target != null ? { target: finding.target } : {}),
    ...(finding.form != null ? { form: finding.form } : {}),
    ...(finding.reason != null ? { reason: finding.reason } : {}),
  }
}
