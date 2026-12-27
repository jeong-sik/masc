import { err, ok, type Result } from './result'

// Compare the digits of the input and the number JSON will send. Moving
// the point or dropping zeroes is fine. Rounding to a different value is not.
function decimal(text: string) {
  const [mantissa, exponent] = text.replace(/^-/, '').split(/[Ee]/) as [string, string?]
  const point = mantissa.indexOf('.')
  const digits = mantissa.replace('.', '').replace(/^0+/, '')
  if (!digits) return '0'
  let end = digits.length
  while (digits[end - 1] === '0') end--
  const scale = point === -1 ? 0 : mantissa.length - point - 1
  return digits.slice(0, end) + 'e' + (Number(exponent ?? 0) - scale + digits.length - end)
}

export function parseWireDecimal(text: string): Result<number, 'syntax' | 'precision'> {
  if (!/^-?\d+(?:\.\d+)?(?:[Ee][+-]?\d+)?$/.test(text)) return err('syntax')
  const value = Number(text)
  if (!Number.isFinite(value) || Math.abs(value) > Number.MAX_SAFE_INTEGER
    || decimal(text) !== decimal(String(value))) return err('precision')
  return ok(value)
}
