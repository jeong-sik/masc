import { html } from '../../lib/html'
import './chart-total.css'

/** A chart's total beside its period, where the eye lands before the line. */
export function ChartTotal(props: { readonly value: string | null; readonly period: string; readonly note?: string | null }) {
  return html`
    <span className="chart-total">
      ${props.value !== null && html`<strong className="mono tnum">${props.value}</strong>`}
      <span>${props.period}</span>
      ${props.note && html`<span>${props.note}</span>`}
    </span>
  `
}
