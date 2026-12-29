import {
  CircleAlert, CircleCheck, CircleCheckBig, CircleDashed, CircleDot, CircleMinus, CircleX, GitMerge,
} from 'lucide-react'
import type { ConnectorItem } from './connector-model'

export type ScanStatusCategory = 'done' | 'resolved' | 'progress' | 'merged' | 'closed' | 'warn' | 'open' | 'unknown'

const RESOLVED_STATUS = /^(resolved|해결됨|해결)$/i
const DONE_STATUS = /^(closed|done|완료|approved|승인됨?)$/i
const PROGRESS_STATUS = /^(in[_ ]progress|진행\s*중|진행|doing|active|working)$/i
const WARN_STATUS = /^(changes[_ ]requested|blocked|차단|보류|warn|warning|alert|failed)$/i
const OPEN_STATUS = /^(new|open|draft|to[_ ]do|할\s*일|backlog|열림|초안)$/i

const statusIcons: Readonly<Record<ScanStatusCategory, typeof CircleCheck>> = {
  done: CircleCheck,
  resolved: CircleCheckBig,
  progress: CircleDot,
  merged: GitMerge,
  closed: CircleX,
  warn: CircleAlert,
  open: CircleDashed,
  unknown: CircleMinus,
}

export function statusCategoryOf(item: ConnectorItem): ScanStatusCategory {
  switch (item.statusCategory) {
    case 'new': return 'open'
    case 'indeterminate': return 'progress'
    case 'done': return 'done'
    case 'unknown': return 'unknown'
    case undefined: break // Other services, including GitHub pull requests.
  }
  const status = item.metadata.status?.trim().toLowerCase() ?? ''
  if (status === 'merged' || status === '병합됨') return 'merged'
  if (item.kind === 'pull_request' && (status === 'closed' || status === '닫힘')) return 'closed'
  if (RESOLVED_STATUS.test(status)) return 'resolved'
  if (WARN_STATUS.test(status)) return 'warn'
  if (DONE_STATUS.test(status)) return 'done'
  if (PROGRESS_STATUS.test(status)) return 'progress'
  if (OPEN_STATUS.test(status)) return 'open'
  return 'open'
}

export function breakdownToneOf(
  category: ScanStatusCategory,
): 'ok' | 'resolved' | 'active' | 'merged' | 'error' | 'warn' | 'quiet' {
  switch (category) {
    case 'done': return 'ok'
    case 'resolved': return 'resolved'
    case 'progress': return 'active'
    case 'merged': return 'merged'
    case 'closed': return 'error'
    case 'warn': return 'warn'
    case 'open':
    case 'unknown': return 'quiet'
  }
}

export interface StatusVisual {
  readonly category: ScanStatusCategory
  readonly icon: typeof CircleCheck
  readonly description?: string
}

export function statusVisual(item: ConnectorItem): StatusVisual {
  const category = statusCategoryOf(item)
  const description = item.statusCategory === undefined ? undefined : ({
    new: 'Jira 분류 · 할 일', indeterminate: 'Jira 분류 · 진행 중',
    done: 'Jira 분류 · 완료', unknown: 'Jira 분류 미확인',
  } as const)[item.statusCategory]
  return { category, icon: statusIcons[category], description }
}
