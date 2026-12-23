// @vitest-environment jsdom

import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { formatCallArguments } from './argument-fields'

afterEach(cleanup)

const rows = (json: string): readonly (readonly [string, string])[] | null => {
  const view = formatCallArguments(json)
  if (!view) return null
  const { container } = render(view)
  return [...container.querySelectorAll('dl > div')].map((row) =>
    [row.querySelector('dt')!.textContent ?? '', row.querySelector('dd')!.textContent ?? ''] as const)
}

describe('formatCallArguments', () => {
  it('draws a message with its line breaks and quotes, every key in the order sent', () => {
    expect(rows(JSON.stringify({ surface: 'slack', channel: '#dev', text: '첫 줄\n"둘째" 줄\n' })))
      .toEqual([['surface', 'slack'], ['채널', '#dev'], ['내용', '첫 줄\n"둘째" 줄']])
  })

  it('keeps the JSON of a value that is not a string, and every digit of a long number', () => {
    expect(rows('{"id":12345678901234567890,"flags":["-f"],"force":true}'))
      .toEqual([['id', '12345678901234567890'], ['flags', '["-f"]'], ['force', 'true']])
  })

  it('keeps the quotes of a string that looks like another value', () => {
    expect(rows(JSON.stringify({ a: 'true', b: '12', c: '', d: ' x ', e: '[1]' })))
      .toEqual([['a', '"true"'], ['b', '"12"'], ['c', '""'], ['d', '" x "'], ['e', '"[1]"']])
  })

  it.each([
    ['a right-to-left override', '{"path":"a\\u202egpj.exe"}'],
    ['a zero-width space', '{"path":"a\\u200bb"}'],
    ['a carriage return', '{"path":"safe\\rrm"}'],
    ['a line separator', '{"path":"a\\u2028b"}'],
  ])('keeps the escape of %s', (_, json) => {
    expect(rows(json)).toEqual([['경로', json.slice('{"path":'.length, -1)]])
  })

  it.each([
    ['a string', '{"path":"a\u202egpj.exe"}', '"a\\u{202e}gpj.exe"'],
    ['a list', '{"path":["a\u200bb"]}', '["a\\u{200b}b"]'],
  ])('writes the code of an unseen character that stands unescaped in %s', (_, json, shown) => {
    expect(rows(json)).toEqual([['경로', shown]])
  })

  it('draws an emoji made of joined parts', () => {
    expect(rows(JSON.stringify({ text: '확인 👩🏽‍💻\n끝' }))).toEqual([['내용', '확인 👩🏽‍💻\n끝']])
  })

  it.each([
    ['a duplicate key', '{"path":"a","path":"b"}'],
    ['a key that is not a plain name', '{"a b":"c"}'],
    ['no arguments', '{}'],
    ['a list', '["a"]'],
    ['text that is not JSON', 'ls -la'],
    ['the mask over a whole input', '[REDACTED]'],
  ])('leaves %s to the JSON view', (_, json) => {
    expect(formatCallArguments(json)).toBeNull()
  })
})
