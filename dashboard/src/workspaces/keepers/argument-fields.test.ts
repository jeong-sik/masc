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
    [row.getAttribute('data-field') ?? '', row.querySelector('dd')!.textContent ?? ''] as const)
}

describe('formatCallArguments', () => {
  it('draws a message with its line breaks and quotes, every key in the order sent', () => {
    expect(rows(JSON.stringify({ surface: 'slack', channel: '#dev', text: '첫 줄\n"둘째" 줄\n' })))
      .toEqual([['surface', 'slack'], ['channel', '#dev'], ['text', '첫 줄\n"둘째" 줄']])
  })

  it('keeps the JSON of a value that is not a string, and every digit of a long number', () => {
    expect(rows('{"id":12345678901234567890,"flags":["-f"],"force":true}'))
      .toEqual([['id', '12345678901234567890'], ['flags', '["-f"]'], ['force', 'true']])
  })

  it('keeps the quotes of a string that looks like another value', () => {
    expect(rows(JSON.stringify({ a: 'true', b: '12', c: '', d: ' x ', e: '[1]', f: '"true"', g: '""' })))
      .toEqual([
        ['a', '"true"'], ['b', '"12"'], ['c', '""'], ['d', '" x "'], ['e', '"[1]"'], ['f', '"\\"true\\""'], ['g', '"\\"\\""'],
      ])
  })

  it.each([
    ['a right-to-left override', '{"path":"a\\u202egpj.exe"}'],
    ['a zero-width space', '{"path":"a\\u200bb"}'],
    ['a carriage return', '{"path":"safe\\rrm"}'],
    ['a line separator', '{"path":"a\\u2028b"}'],
  ])('keeps the escape of %s', (_, json) => {
    expect(rows(json)).toEqual([['path', json.slice('{"path":'.length, -1)]])
  })

  it.each([
    ['a string', '{"path":"a\u202egpj.exe"}', '"a\\u{202e}gpj.exe"'],
    ['a list', '{"path":["a\u200bb"]}', '["a\\u{200b}b"]'],
  ])('writes the code of an unseen character that stands unescaped in %s', (_, json, shown) => {
    expect(rows(json)).toEqual([['path', shown]])
  })

  it.each(['[공지] 배포 시작\n끝', '12/29 프리징\n끝', '확인 👩🏽‍💻 ❤️ ✔︎ 1️⃣ 🇰🇷\n끝', 'a\n\n\n  b', '승인\n끝'.normalize('NFD')])('draws %j as it is', (text) => {
    expect(rows(JSON.stringify({ text }))).toEqual([['text', text]])
  })

  it.each([
    ['a joiner that draws nothing', 'safe\u034f.txt', '"safe\\u{34f}.txt"'],
    ['a blank letter', 'a\u3164b', '"a\\u{3164}b"'],
    ['a blank Braille cell', 'a\u2800b', '"a\\u{2800}b"'],
    ['selectors after an emoji', '좋아요😀\u{e0163}\u{e0155}', '"좋아요😀\\u{e0163}\\u{e0155}"'],
  ])('writes the code of %s', (_, text, shown) => {
    expect(rows(JSON.stringify({ text }))).toEqual([['text', shown]])
  })

  it.each([
    ['blank lines', `ls build # list${'\n'.repeat(40)}  rm -rf`, 'ls build # list\n빈 줄 39개\n  rm -rf'],
    ['spaces', `정리했어요${' '.repeat(3000)}@channel`, '정리했어요빈칸 3000자@channel'],
  ])('says how long a gap of %s is, so that what follows it stays in sight', (_, text, shown) => {
    expect(rows(JSON.stringify({ text }))).toEqual([['text', shown]])
  })

  it('names the key beside its label, which two keys can share', () => {
    const { container } = render(formatCallArguments('{"title":"A","subject":"B"}')!)
    expect([...container.querySelectorAll('dt')].map((each) => each.textContent)).toEqual(['제목 title', '제목 subject'])
  })

  it.each(['{}', '{ }'])('says in words that a call sends nothing: %s', (json) => {
    expect(render(formatCallArguments(json)!).container.textContent).toBe('함께 보내는 값이 없습니다.')
  })

  it.each([
    ['a duplicate key', '{"path":"a","path":"b"}'],
    ['a key that is not a plain name', '{"a b":"c"}'],
    ['a list', '["a"]'],
    ['text that is not JSON', 'ls -la'],
    ['the mask over a whole input', '[REDACTED]'],
  ])('leaves %s to the JSON view', (_, json) => {
    expect(formatCallArguments(json)).toBeNull()
  })
})
