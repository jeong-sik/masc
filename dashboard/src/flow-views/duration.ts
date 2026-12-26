const pad = (part: number) => String(part).padStart(2, '0')

/** The two largest parts of a length of time. */
export function lengthParts(seconds: number): readonly { readonly digits: string; readonly unit: string }[] {
  const whole = Math.max(0, Math.floor(seconds))
  const minutes = Math.floor(whole / 60)
  const hours = Math.floor(minutes / 60)
  if (hours > 0) return [{ digits: String(hours), unit: '시간' }, { digits: pad(minutes % 60), unit: '분' }]
  if (minutes > 0) return [{ digits: String(minutes), unit: '분' }, { digits: pad(whole % 60), unit: '초' }]
  return [{ digits: String(whole), unit: '초' }]
}

/** For a line of words: `3시간 12분`, `12분`, `40초`. */
export function lengthText(seconds: number): string {
  const [first, second] = lengthParts(seconds)
  if (first === undefined) return ''
  return first.unit === '시간' && second !== undefined && second.digits !== '00'
    ? `${first.digits}시간 ${Number(second.digits)}분`
    : `${first.digits}${first.unit}`
}
