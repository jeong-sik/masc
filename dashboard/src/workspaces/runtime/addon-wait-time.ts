import { html } from '../../lib/html'

export function WaitTime({ seconds }: { seconds: number }) {
  const date = new Date(seconds * 1000)
  return html`<time dateTime=${date.toISOString()}>${date.toLocaleString('ko-KR', {
    month: 'long', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23', timeZoneName: 'short',
    second: date.getSeconds() ? '2-digit' : undefined,
  })}</time>`
}
