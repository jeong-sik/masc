import { html } from '../../lib/html'
import { channelWriterLabels, isChannelWriter, parseWriterFilter, writerFilterLabel } from '../../lib/patchbay-channel-writers'
import './patchbay-connector-filter.css'

interface Props {
  readonly value: string
  readonly writers: readonly string[]
  readonly disabled: boolean
  readonly onChange: (value: string) => void
}

export function ConnectorFilter({ value, writers, disabled, onChange }: Props) {
  const choices = [...new Set(writers.filter(isChannelWriter))]
  const filter = parseWriterFilter(value)
  const selected = filter.kind === 'writer' ? filter.writers : []
  if (choices.length === 0 || filter.kind === 'unsupported' || selected.some((name) => !choices.includes(name))) {
    return html`<span className="pb-field" data-testid="pb-cable-writers">
      원문 작성자 · ${writerFilterLabel(value)} (현재 편집할 수 없음)
    </span>`
  }

  return html`
    <fieldset className="pb-connector-filter" data-testid="pb-cable-writers" disabled=${disabled}>
      <legend>원문 작성자 · 하나라도 일치</legend>
      <div>
        <button type="button" className="pb-seg-item" aria-pressed=${filter.kind === 'any'}
          onClick=${() => onChange('any')}>모든 작성자</button>
        ${choices.map((writer) => {
          const checked = selected.includes(writer)
          return html`
            <label key=${writer}>
              <input type="checkbox" checked=${checked} disabled=${checked && selected.length === 1}
                onChange=${() => {
                  const next = choices.filter((name) => name === writer ? !checked : selected.includes(name))
                  if (next.length > 0) onChange(`writer:${next.join(',')}`)
                }} />
              ${channelWriterLabels[writer]}
            </label>
          `
        })}
      </div>
    </fieldset>
  `
}
