type Unit = 'hour' | 'minute' | 'second'
const LABEL: Readonly<Record<Unit, string>> = { hour: '시간', minute: '분', second: '초' }
interface Part { readonly n: number; readonly unit: Unit }

function partsOf(seconds: number): readonly [Part, Part?] {
  const whole = Math.max(0, Math.floor(seconds))
  const minutes = Math.floor(whole / 60)
  const hours = Math.floor(minutes / 60)
  if (hours > 0) return [{ n: hours, unit: 'hour' }, { n: minutes % 60, unit: 'minute' }]
  if (minutes > 0) return [{ n: minutes, unit: 'minute' }, { n: whole % 60, unit: 'second' }]
  return [{ n: whole, unit: 'second' }]
}

export interface Span { readonly n: number; readonly unit: string }

/** A length of time in its largest whole unit, rounded down. */
export function spanOf(seconds: number): Span {
  const [first] = partsOf(seconds)
  if (first.unit === 'hour' && first.n >= 24) return { n: Math.floor(first.n / 24), unit: '일' }
  return { n: first.n, unit: LABEL[first.unit] }
}

/** The two largest parts for a clock with a fixed-width second field. */
export function lengthParts(seconds: number): readonly { readonly digits: string; readonly unit: string }[] {
  const [first, second] = partsOf(seconds)
  const parts = [{ digits: String(first.n), unit: LABEL[first.unit] }]
  if (second !== undefined) parts.push({ digits: String(second.n).padStart(2, '0'), unit: LABEL[second.unit] })
  return parts
}

/** For a line of words: `3시간 12분`, `12분`, `40초`. */
export function lengthText(seconds: number): string {
  const [first, second] = partsOf(seconds)
  const lead = `${first.n}${LABEL[first.unit]}`
  return second?.unit === 'minute' && second.n > 0 ? `${lead} ${second.n}${LABEL[second.unit]}` : lead
}
