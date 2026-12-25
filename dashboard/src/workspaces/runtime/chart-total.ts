import { html } from '../../lib/html'
import './chart-total.css'

/** The total of what a chart draws, where the eye lands before the line. */
export function ChartTotal(props: { readonly value: string | null; readonly note?: string | null }) {
  return html`
    <span className="chart-total">
      ${props.value !== null && html`<strong className="mono tnum">${props.value}</strong>`}
      ${props.note && html`<span>${props.note}</span>`}
    </span>
  `
}
