const fractionalMs = new Intl.NumberFormat('ko-KR', { maximumSignificantDigits: 3 })

const share = new Intl.NumberFormat('ko-KR', { maximumFractionDigits: 2 })

/** A measured share. Reserve the endpoints for actual zero and full coverage. */
export function formatSharePercent(percent: number, separator = ''): string {
  if (percent > 0 && percent < 0.01) return `<0.01${separator}%`
  if (percent > 99.99 && percent < 100) return `>99.99${separator}%`
  return `${share.format(percent)}${separator}%`
}

export function formatPercent(val: number): string {
  if (!Number.isFinite(val)) return '없음'
  return `${val.toFixed(1)}%`
}

export function formatMs(val: number): string {
  if (!Number.isFinite(val)) return '없음'
  if (val > 0 && val < 1) return `${fractionalMs.format(val)}ms`
  if (val >= 1000) return `${(val / 1000).toFixed(2)}s`
  return `${Math.round(val)}ms`
}
