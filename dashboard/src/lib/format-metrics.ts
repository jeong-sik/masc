const fractionalMs = new Intl.NumberFormat('ko-KR', { maximumSignificantDigits: 3 })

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
