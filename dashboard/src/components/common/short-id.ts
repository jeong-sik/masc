import { useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { shortIdentifier } from '../../lib/short-id'
import { copyToClipboard } from './copyable-code'

const COPIED_LABEL_MS = 1600

/**
 * An identifier shortened for reading, with the whole value on hover and a button that copies it. The whole value is
 * also what a screen reader reads from the button's name, so nothing is lost by the short form.
 */
export function ShortId(props: { readonly value: string; readonly what: string }) {
  const [copied, setCopied] = useState(false)
  useEffect(() => {
    if (!copied) return undefined
    const timer = setTimeout(() => setCopied(false), COPIED_LABEL_MS)
    return () => clearTimeout(timer)
  }, [copied])
  return html`
    <span className="ap-short-id">
      <code className="mono" title=${props.value}>${shortIdentifier(props.value)}</code>
      <button
        type="button"
        className="ap-copy"
        aria-label=${`${props.what} 복사: ${props.value}`}
        onClick=${() => { void copyToClipboard(props.value).then((ok) => { if (ok) setCopied(true) }) }}
      >
        ${copied ? '복사됨' : '복사'}
      </button>
    </span>
  `
}
