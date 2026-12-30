/**
 * Authoritative Tool Boundary labels and badge derived from GraphQL
 * `DashboardToolBoundary` (never inferred from tool name prefixes).
 */

import { html } from '../../lib/html'
import type { DashboardToolBoundary } from '../../__generated__/ToolsTabDashboardToolsQuery.graphql'

export type ToolBoundary = Exclude<DashboardToolBoundary, '%future added value'>

const labels: Record<ToolBoundary, string> = {
  INTERNAL_CORE: '내부 코어',
  PUBLIC_MCP: '외부·공용 MCP',
  SPAWNED_AGENT_MCP: '파생 에이전트 MCP',
  LANE_ADDON_EXPORT: 'Add-on 모듈',
}

export const TOOL_BOUNDARIES = Object.keys(labels) as readonly ToolBoundary[]

export function parseToolBoundary(raw: unknown): ToolBoundary {
  if (typeof raw !== 'string') throw new Error('알 수 없는 도구 경계 값입니다.')
  if (Object.hasOwn(labels, raw)) return raw as ToolBoundary
  throw new Error(`알 수 없는 도구 경계 값: ${raw}`)
}

export function toolBoundaryLabel(boundary: ToolBoundary): string {
  return labels[boundary]
}

function boundaryColors(boundary: ToolBoundary): { fg: string; bg: string; border: string } {
  switch (boundary) {
    case 'INTERNAL_CORE':
      return { fg: 'var(--fg-2)', bg: 'var(--chip-bg)', border: 'var(--line-quiet)' }
    case 'PUBLIC_MCP':
      return { fg: 'var(--info-fg)', bg: 'var(--info-soft)', border: 'var(--info-border, var(--line-2))' }
    case 'SPAWNED_AGENT_MCP':
      return { fg: 'var(--warn-fg)', bg: 'var(--warn-soft)', border: 'var(--warn-border, var(--line-2))' }
    case 'LANE_ADDON_EXPORT':
      return { fg: 'var(--ok-fg)', bg: 'var(--ok-soft)', border: 'var(--ok-border, var(--line-2))' }
  }
}

export function ToolBoundaryBadge({ boundary }: { boundary: ToolBoundary }) {
  const colors = boundaryColors(boundary)
  return html`
    <span
      data-testid=${`tool-boundary-${boundary}`}
      data-boundary=${boundary}
      style=${{
        display: 'inline-block',
        padding: 'var(--sp-0) var(--sp-2)',
        borderRadius: 'var(--radius-sm)',
        fontSize: 'var(--fs-11)',
        fontWeight: 500,
        lineHeight: 1.4,
        whiteSpace: 'nowrap',
        color: colors.fg,
        background: colors.bg,
        border: `1px solid ${colors.border}`,
      }}
    >
      ${toolBoundaryLabel(boundary)}
    </span>
  `
}
