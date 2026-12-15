import { validMcpUri } from './connector-mcp-uri'
import type { InputField } from './connector-input'

// Early field feedback. The Keeper still validates each actual response.
// Shared default and submission examples live in test/fixtures/connector-input-formats.json.
const atom = /^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+$/
function email(value: string) {
  const [local, domain, extra] = value.split('@')
  if (!local || !domain || extra !== undefined || domain.length > 253 || /\s/.test(value)) return false
  const labels = domain.split('.')
  return local.split('.').every(part => atom.test(part)) && /[A-Za-z]/.test(labels.at(-1)!)
    && labels.every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(label))
}

export function formatProblem(format: InputField['format'], value: string): string | null {
  switch (format) {
    case undefined: return null
    case 'email': return email(value) ? null : '올바른 이메일 주소를 입력하세요.'
    case 'uri': return validMcpUri(value) ? null : '올바른 전체 URI를 입력하세요.'
    case 'date':
    case 'date-time': {
      const day = value.slice(0, 10)
      const date = new Date(day + 'T00:00:00Z')
      if (!/^\d{4}-\d\d-\d\d$/.test(day) || !Number.isFinite(date.getTime()) || !date.toISOString().startsWith(day)
        || (format === 'date' && day !== value)) return '유효한 날짜를 입력하세요.'
      const time = /^[Tt](?:[01]\d|2[0-3]):[0-5]\d:(?:[0-5]\d|60)(?:\.\d+)?(?:[Zz]|[+-](?:[01]\d|2[0-3]):[0-5]\d)$/
      return format === 'date-time' && !time.test(value.slice(10)) ? '시간대를 포함한 날짜와 시간을 입력하세요.' : null
    }
  }
}
