import {
  CircleAlert, CircleCheck, CircleCheckBig, CircleDashed, CircleDot, CircleX, GitMerge,
} from 'lucide-react'
import type { ConnectorItem } from './connector-model'

export type ScanStatusCategory = 'done' | 'resolved' | 'progress' | 'merged' | 'closed' | 'warn' | 'open'

const RESOLVED_STATUS = /^(resolved|해결됨|해결|verified|qa|review|검토)$/i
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
}

export function statusCategoryOf(item: ConnectorItem): ScanStatusCategory {
  const status = item.metadata.status?.trim().toLowerCase() ?? ''
  if (status === 'merged' || status === '병합됨') return 'merged'
  if (item.kind === 'pull_request' && (status === 'closed' || status === '닫힘')) return 'closed'
  if (RESOLVED_STATUS.test(status)) return 'resolved'
  if (WARN_STATUS.test(status)) return 'warn'
  if (DONE_STATUS.test(status)) return 'done'
  if (PROGRESS_STATUS.test(status)) return 'progress'
  if (OPEN_STATUS.test(status)) return 'open'
  const category = item.statusCategory?.toLowerCase()
  if (category === 'done') return 'done'
  if (category === 'indeterminate') return 'progress'
  if (category === 'new') return 'open'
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
    case 'open': return 'quiet'
  }
}

export interface StatusVisual {
  readonly category: ScanStatusCategory
  readonly icon: typeof CircleCheck
}

export function statusVisual(item: ConnectorItem): StatusVisual {
  const category = statusCategoryOf(item)
  return { category, icon: statusIcons[category] }
}
