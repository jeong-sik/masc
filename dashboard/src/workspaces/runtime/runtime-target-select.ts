/**
 * The select for a configuration field that names a runtime or a lane (field
 * kind `runtime_target`). It offers the server's values grouped by standing,
 * verified first. While the runtime document is not read it offers them as the
 * server sent them, so the field stays editable.
 */

import { useEffect, useMemo, type SyntheticEvent } from 'react'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { groupRuntimeTargets } from './runtime-target-groups'
import { loadRuntimeResolved } from './types'
import type { RuntimeResolvedPayload } from './types'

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
  const resolved = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>('runtime:resolved').value

  useEffect(() => {
    void resourceCache.fetch<RuntimeResolvedPayload>('runtime:resolved', loadRuntimeResolved, {
      ttlMs: 15_000,
      topics: ['runtime', 'runtime_resolved', 'provider_standing', 'quota', 'config'],
      reason: 'mount',
    })
  }, [])

  const groups = useMemo(
    () => (resolved.kind === 'value' ? groupRuntimeTargets(values, resolved.data) : null),
    [resolved, values],
  )

  return html`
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
    ${resolved.kind === 'failed' && html`
      <div className="kp-roster-sub" role="status">런타임 상태를 읽지 못해 상태 없이 보여요.</div>
    `}
  `
}
