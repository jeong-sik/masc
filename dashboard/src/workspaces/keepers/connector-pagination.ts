import { asRecord, asString } from '../../lib/json-coerce'
import { isCount, type Service, type Row, type ListResult } from './connector-model'

function hasLaterPage(current: unknown, pages: unknown) {
  return isCount(current) && current > 0 && isCount(pages) && current < pages
}

// Keep only the presence of a continuation, never the cursor itself.
// Dropbox also returns a cursor on the last page, when has_more is false.
function serviceHasMore(service: Service, row: Row): boolean {
  switch (service) {
    case 'github': return (Array.isArray(row.issues) || Array.isArray(row.review_threads))
      && asRecord(row.pageInfo)?.hasNextPage === true
    case 'slack': {
      const messages = asRecord(row.messages) ?? row
      const pagination = asRecord(messages.pagination)
      const paging = asRecord(messages.paging)
      return !!asString(pagination?.next_cursor)
        || hasLaterPage(pagination?.page, pagination?.page_count)
        || hasLaterPage(paging?.page, paging?.pages)
    }
    case 'google': {
      const next = asRecord(row.queries)?.nextPage
      return Array.isArray(next) && next.some(entry => asRecord(entry) !== null)
    }
    case 'cloudflare': {
      const info = asRecord(row.result_info)
      return !!asString(info?.cursor) || hasLaterPage(info?.page, info?.total_pages)
    }
    case 'atlassian': return (Array.isArray(row.issues) && row.isLast === false)
      || asRecord(asRecord(row.issues)?.pageInfo)?.hasNextPage === true
    case 'spotify': return !!asString(asRecord(row.tracks)?.next ?? row.next)
    case 'applemusic': return !!asString(asRecord(asRecord(row.results)?.songs)?.next ?? row.next)
    case 'datadog':
      return (Array.isArray(row.logs) && !!asString(row.nextLogId))
        || !!asString(asRecord(asRecord(row.meta)?.page)?.after) || !!asString(asRecord(row.links)?.next)
    default: return false
  }
}

const policyLabels = new Map([
  ['SPAM', '스팸'], ['CONFIDENTIAL', '기밀'], ['ENCRYPTED', '암호화'],
  ['SUSPICIOUS_SENDER', '발신자 보호 정책'], ['SUSPICIOUS_CONTENT', '콘텐츠 보호 정책'],
  ['PROMPT_INJECTION_SUSPECTED', '콘텐츠 보호 정책'], ['DATA_PROTECTION_POLICY', '데이터 보호 정책'],
])

// Gmail counts omitted threads per reason. These are lower bounds, never a
// continuation or a reason to retry. Keep unrecognized reasons out of the UI.
function gmailExclusions(row: Row) {
  const omitted = asRecord(row.omittedContent)
  if (!omitted || !Array.isArray(row.threads)) return
  if (!Array.isArray(omitted.omittedReasonCounts)) return {}
  let minimum = 0
  const reasons = new Set<string>()
  const codes = new Set<string>()
  for (const entry of omitted.omittedReasonCounts) {
    const reason = asRecord(entry)
    const count = reason?.omittedCount
    const code = reason?.reason
    if (!isCount(count) || typeof code !== 'string' || codes.has(code) || !isCount(minimum + count)) return {}
    codes.add(code)
    minimum += count
    const label = policyLabels.get(code)
    if (label && count) reasons.add(label)
  }
  return minimum > 0 ? { minimum, reasons: [...reasons] } : {}
}

export function pageInfo(service: Service, row: Row | null, view: ListResult): ListResult['page'] {
  const page = view.page
  if (!row) return page
  const more = page?.more === true || row.has_more === true || row.hasMore === true
    || serviceHasMore(service, row)
    || [row.nextPageToken, row.next_page_token, row.NextToken, row.ContinuationToken, row['@odata.nextLink'],
      asRecord(row.response_metadata)?.next_cursor, asRecord(row.next_page)?.offset,
      asRecord(row._links)?.next].some(value => !!asString(value))
  const incomplete = page?.incomplete === true || row.incompleteSearch === true || row.incomplete_results === true
    || (row.truncated === true && ['googlecalendar', 'gmail', 'microsoft', 'resend'].includes(service))
  // A total describes the entire query, not the position of the current page.
  const reported = service === 'github' && [row.issues, row.items, row.jobs, row.workflow_runs,
    row.check_runs, row.statuses, row.labels, row.review_threads].some(Array.isArray)
    ? row.total_count ?? row.totalCount
    : service === 'atlassian' && [row.issues, row.comments, row.results].some(Array.isArray) ? row.total : undefined
  const total = isCount(reported) && reported > view.items.length ? reported : page?.total
  const excluded = service === 'gmail' ? gmailExclusions(row) : undefined
  if (!page && !more && !incomplete && total === undefined && !excluded) return
  return { ...page, more, incomplete, total, excluded }
}
