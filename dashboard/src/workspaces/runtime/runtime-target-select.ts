/**
 * The select for a configuration field that names a runtime or a lane (field
 * kind `runtime_target`). It offers the server's values grouped by standing,
 * verified first. While the runtime document is not read it offers them as the
 * server sent them, so the field stays editable.
 */

import { useEffect, useMemo, type SyntheticEvent } from 'react'
import { sessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { groupRuntimeTargets } from './runtime-target-groups'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_TOPICS,
  RUNTIME_RESOLVED_TTL_MS,
  type RuntimeResolvedPayload,
} from './types'

/** What an empty assignment reads as: the Keeper takes the default route. */
export const NO_RUNTIME_ASSIGNMENT_LABEL = '배정 없음 (기본 라우트)'

/** Said while a field shows runtime standing from an earlier read because the
 *  latest read failed. */
export const RUNTIME_REFRESH_FAILED_NOTICE = '런타임 상태를 새로 읽지 못해 이전에 읽은 상태로 보여요.'

export interface RuntimeTargetSelectProps {
  readonly label: string
  readonly className: string
  readonly values: readonly string[]
  readonly value: string
  /** What the empty value reads as. */
  readonly emptyLabel: string
  /** The empty value is a choice of its own. Otherwise it only says that the
   *  field holds nothing, and is not offered once a value is set. */
  readonly emptySelectable: boolean
  readonly disabled?: boolean
  readonly onChange: (value: string) => void
}

export function RuntimeTargetSelect(props: RuntimeTargetSelectProps) {
  const { values, value } = props
  const epoch = sessionEpoch.value
  const resolved = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY).value
  // The server marks the held document stale when a standing moves. Read it
  // again then, and when the session changes. A read that failed is not read
  // again here: that would loop on a server that answers with an error.
  const heldIsStale = resolved.kind === 'value' && resolved.stale && resolved.refreshError === undefined

  useEffect(() => {
    void resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RUNTIME_RESOLVED_TTL_MS,
      topics: RUNTIME_RESOLVED_TOPICS,
      reason: 'mount',
    })
  }, [epoch, heldIsStale])

  const groups = useMemo(
    () => (resolved.kind === 'value' ? groupRuntimeTargets(values, resolved.data) : null),
    [resolved, values],
  )
  const notice =
    resolved.kind === 'failed'
      ? '런타임 상태를 읽지 못해 상태 없이 보여요.'
      : resolved.kind === 'value' && resolved.refreshError !== undefined
        ? RUNTIME_REFRESH_FAILED_NOTICE
        : null

  // One element, so a field row that lays out its label and editor side by
  // side keeps its two columns when the notice shows.
  return html`
    <div className="kp-runtime-target">
      <select
        className=${props.className}
        aria-label=${props.label}
        disabled=${props.disabled ?? false}
        value=${value}
        onChange=${(event: SyntheticEvent) => props.onChange((event.currentTarget as HTMLSelectElement).value)}
      >
        ${(props.emptySelectable || value === '') && html`
          <option value="" disabled=${!props.emptySelectable}>${props.emptyLabel}</option>
        `}
        ${groups === null
          ? values.map((id) => html`<option key=${id} value=${id}>${id}</option>`)
          : groups.map((group) => html`
              <optgroup key=${group.key} label=${group.label}>
                ${group.options.map((option) => html`<option key=${option.value} value=${option.value}>${option.label}</option>`)}
              </optgroup>
            `)}
      </select>
      ${notice !== null && html`<div className="kp-roster-sub" role="status">${notice}</div>`}
    </div>
  `
}
