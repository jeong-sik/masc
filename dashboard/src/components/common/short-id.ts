import '../../styles/features/short-id.css'
import { html } from '../../lib/html'
import { shortIdentifier } from '../../lib/short-id'
import { useCopyFeedback } from './use-copy-feedback'

const COPIED_LABEL_MS = 1600

interface Identifier {
  readonly value: string
  readonly what: string
}

/**
 * An identifier shortened for reading, with the whole value on hover and a button that copies it. The whole value is
 * also what a screen reader reads from the button's name, so nothing is lost by the short form. When the browser
 * refuses the copy the button says so, because the short form is all that is on screen.
 */
export function ShortId(props: Identifier) {
  return html`
    <span className="ap-short-id">
      <code className="mono" title=${props.value}>${shortIdentifier(props.value)}</code>
      <${CopyIdButton} key=${props.value} ...${props} />
    </span>
  `
}

export function CopyIdButton(props: Identifier) {
  const { feedback, copy } = useCopyFeedback({ durationMs: COPIED_LABEL_MS, recordFailure: true })
  return html`
    <button
      type="button"
      className="ap-copy"
      aria-label=${`${props.what} 복사: ${props.value}`}
      aria-live="polite"
      onClick=${() => { void copy('default', props.value) }}
    >
      ${feedback === null ? '복사' : feedback.ok ? '복사됨' : '복사 안 됨'}
    </button>
  `
}
