import { asRecord, asString } from '../../lib/json-coerce'
import { recordedArgs, type Service, type Row, type ListResult } from './connector-model'
import { isCount } from '../../lib/type-guards'

function hasLaterPage(current: unknown, pages: unknown) {
  return isCount(current) && current > 0 && isCount(pages) && current < pages
}

function githubCollection(row: Row) {
  return [row.issues, row.items, row.jobs, row.workflow_runs, row.workflows, row.artifacts,
    row.check_runs, row.labels, row.review_threads, row.comments, row.sub_issues, row.files].some(Array.isArray)
}

// Keep only the presence of a continuation, never the cursor itself.
// Dropbox also returns a cursor on the last page, when has_more is false.
function serviceHasMore(service: Service, row: Row): boolean {
  switch (service) {
    case 'github': return githubCollection(row)
      && asRecord(row.pageInfo)?.hasNextPage === true
    case 'slack': {
      const messages = asRecord(row.messages) ?? row
      const pagination = asRecord(messages.pagination)
      const paging = asRecord(messages.paging)
      return !!asString(pagination?.next_cursor)
        || hasLaterPage(pagination?.page, pagination?.page_count)
        || hasLaterPage(paging?.page, paging?.pages)
    }
    case 'googletasks': return row.hasMoreItems === true
    case 'google': {
      const next = asRecord(row.queries)?.nextPage
      return Array.isArray(next) && next.some(entry => asRecord(entry) !== null)
    }
    case 'cloudflare': {
      const info = asRecord(row.result_info)
      return !!asString(info?.cursor) || hasLaterPage(info?.page, info?.total_pages)
    }
    case 'atlassian': return ([row.issues, row.comments, row.values].some(Array.isArray) && row.isLast === false)
      || asRecord(asRecord(row.issues)?.pageInfo)?.hasNextPage === true
    case 'spotify': return !!asString(asRecord(row.tracks)?.next ?? row.next)
    case 'applemusic': return !!asString(asRecord(asRecord(row.results)?.songs)?.next ?? row.next)
    case 'pagerduty': return row.more === true
    case 'vercel': return isCount(asRecord(row.pagination)?.next)
    case 'zendesk': return typeof row.next_page === 'string' && !!row.next_page
    case 'datadog':
      return (Array.isArray(row.logs) && !!asString(row.nextLogId))
        || !!asString(asRecord(asRecord(row.meta)?.page)?.after) || !!asString(asRecord(row.links)?.next)
    default: return false
  }
}

export function pageInfo(service: Service, row: Row | null, count: number, input?: unknown,
  prior?: ListResult['page']): ListResult['page'] {
  // A later page says nothing about the presence of a subsequent page.
  const args = recordedArgs(input)
  const continued = (isCount(args?.page) && args.page > 1) || !!asString(args?.pageToken)
    || (service === 'github' && (!!asString(args?.after) || (!!row && githubCollection(row)
      && asRecord(row.pageInfo)?.hasPreviousPage === true)))
  const page = prior ?? (continued ? { more: false, incomplete: false } : undefined)
  if (!row) return page
  const more = page?.more === true || row.has_more === true || row.hasMore === true
    || serviceHasMore(service, row)
    || [row.nextPageToken, row.next_page_token, row.NextToken, row.ContinuationToken, row['@odata.nextLink'],
      asRecord(row.response_metadata)?.next_cursor, asRecord(row.next_page)?.offset,
      asRecord(row._links)?.next].some(value => !!asString(value))
  const incomplete = page?.incomplete === true || row.incompleteSearch === true || row.incomplete_results === true
    || (row.truncated === true && ['googlecalendar', 'gmail', 'microsoft', 'resend'].includes(service))
  // A total describes the entire query, not the position of the current page.
  const reported = service === 'github' && githubCollection(row)
    ? row.total_count ?? row.totalCount
    : service === 'atlassian' && [row.issues, row.comments, row.values, row.results].some(Array.isArray) ? row.total : undefined
  const total = isCount(reported) && reported > count ? reported : page?.total
  if (!page && !more && !incomplete && total === undefined) return
  return { ...page, more, incomplete, total }
}
