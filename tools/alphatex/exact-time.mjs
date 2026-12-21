// Exact nanosecond time as BigInt [numerator, denominator] pairs. Native plans
// receive them as canonical decimal fractions (ExactNanoseconds in MidiTransport.swift).
export function gcd(a, b) {
  a = a < 0n ? -a : a
  b = b < 0n ? -b : b
  while (b) [a, b] = [b, a % b]
  return a
}
export function reduceRational(n, d) {
  if (d === 0n) throw new RangeError('Rational denominator cannot be zero')
  if (d < 0n) { n = -n; d = -d }
  const g = gcd(n, d)
  return [n / g, d / g]
}
export function addRational([a, b], [c, d]) { return reduceRational(a * d + c * b, b * d) }
export function subRational([a, b], [c, d]) { return reduceRational(a * d - c * b, b * d) }
export function cmpRational([a, b], [c, d]) {
  if (b === 0n || d === 0n) throw new RangeError('Rational denominator cannot be zero')
  if (b < 0n) { a = -a; b = -b }
  if (d < 0n) { c = -c; d = -d }
  return a * d < c * b ? -1 : a * d > c * b ? 1 : 0
}
export function absRational([n, d]) {
  if (d === 0n) throw new RangeError('Rational denominator cannot be zero')
  if (d < 0n) { n = -n; d = -d }
  return [n < 0n ? -n : n, d]
}
export function floorDiv(n, d) {
  if (d === 0n) throw new RangeError('Division by zero')
  if (d < 0n) { n = -n; d = -d }
  const q = n / d, r = n % d
  return q - (r < 0n ? 1n : 0n)
}
export function rationalToNumber([n, d]) { return Number(n / d) + Number(n % d) / Number(d) }
export function rationalToFraction([n, d]) { return { numerator: String(n), denominator: String(d) } }
export function fraction(n, d) { const [rn, rd] = reduceRational(n, d); return { numerator: String(rn), denominator: String(rd) } }
export function rational(value) { return [BigInt(value.numerator), BigInt(value.denominator)] }
// A binary64 tempo is itself an exact dyadic rational.
export function binary(value) {
  if (!Number.isFinite(value) || value <= 0) throw new Error('Invalid exact tempo')
  const view = new DataView(new ArrayBuffer(8)); view.setFloat64(0, value)
  const bits = view.getBigUint64(0), exponent = Number(bits >> 52n & 2047n)
  const mantissa = (bits & ((1n << 52n) - 1n)) + (exponent ? 1n << 52n : 0n), shift = exponent ? exponent - 1075 : -1074
  return shift >= 0 ? [mantissa << BigInt(shift), 1n] : [mantissa, 1n << BigInt(-shift)]
}
export function projectNanoseconds(project, position) {
  const [tempoN, tempoD] = binary(project.tempo)
  return [BigInt(position) * 60n * 1_000_000_000n * tempoD, BigInt(project.ppq) * tempoN]
}
// The binary64 display native code compares with an exact start. A loop
// piece's startSeconds shows its exact start before rounding; native
// MidiRegion.start is rounded up to whole nanoseconds, so the two may differ.
export function exactSeconds(n, d) {
  d *= 1_000_000_000n
  const result = Number(n / d) + Number(n % d) / Number(d)
  if (!Number.isFinite(result)) throw new Error('Exact time is not representable')
  return result
}
// MidiRegion.boundary(copy): start + copy * period, rounded up once to whole
// nanoseconds and divided by 1e9 in binary64.
export function regionEdgeSeconds(start, period, copy) {
  const [sn, sd] = rational(start), [pn, pd] = rational(period)
  const n = sn * pd + BigInt(copy) * pn * sd, d = sd * pd
  return Number(n / d + (n % d ? 1n : 0n)) / 1e9
}
