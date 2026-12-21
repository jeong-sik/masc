import { describe, expect, it } from 'vitest'
import { isUnknownDocumentAnswer, unknownDocumentStep } from './unknown-document'

function memoryStorage(): Pick<Storage, 'getItem' | 'setItem'> {
  const values = new Map<string, string>()
  return {
    getItem: key => values.get(key) ?? null,
    setItem: (key, value) => { values.set(key, value) },
  }
}

describe('unknown document', () => {
  it('reads the error code the server gives an id it does not hold', () => {
    const answer = (code: string) => ({ errors: [{ message: 'm', extensions: { code } }] })
    expect(isUnknownDocumentAnswer(answer('UNKNOWN_DOCUMENT'))).toBe(true)
    expect(isUnknownDocumentAnswer(answer('DOCUMENTS_UNAVAILABLE'))).toBe(false)
    expect(isUnknownDocumentAnswer({ errors: [{ message: 'Send either query or documentId, not both' }] })).toBe(false)
    expect(isUnknownDocumentAnswer('UNKNOWN_DOCUMENT')).toBe(false)
  })

  it('reloads once per bundle hash, then shows the error', () => {
    const storage = memoryStorage()
    expect(unknownDocumentStep('a'.repeat(64), storage)).toBe('reload')
    expect(unknownDocumentStep('a'.repeat(64), storage)).toBe('show')
    // A reload that brought another bundle may reload once more.
    expect(unknownDocumentStep('b'.repeat(64), storage)).toBe('reload')
    expect(unknownDocumentStep('b'.repeat(64), storage)).toBe('show')
  })

  it('never reloads a tab that sends texts', () => {
    expect(unknownDocumentStep(null, memoryStorage())).toBe('show')
  })
})
