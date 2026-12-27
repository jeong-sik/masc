// @vitest-environment jsdom
import { expect, it, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { beatIn } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { gpInspector } from '../../../../tools/alphatex/studio-web/gp-inspector.mjs'
import { pendingLyrics } from '../../../../tools/alphatex/studio-web/gp-lyrics-panel.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { append, child } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open(String.raw`\track "A" \instrument 25 ` + body)
const word = (archive, bar, beat, verse) =>
  beatIn(archive.current.score, { ...at, bar, beat }).lyrics?.[verse] ?? ''

function editor(archive, bar = 0, accept = () => true) {
  const host = document.createElement('section')
  document.body.append(host)
  onTestFinished(() => host.remove())
  let pos = { ...at, bar }
  function refresh() {
    gpInspector(host, 'text', archive.current, pos, (change, move, afterWrite) => {
      if (!accept()) {
        refresh()
        return false
      }
      archive.edit(change)
      afterWrite?.()
      pos = { ...pos, ...move }
      refresh()
      return true
    }, { engine, zip })
  }
  refresh()
  const field = key => host.querySelector('[data-gp-field="' + key + '"]')
  const action = key => host.querySelector('[data-gp-action="' + key + '"]')
  const input = (key, value) => {
    const element = field(key)
    element.value = String(value)
    element.dispatchEvent(new Event(element.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true }))
  }
  const preview = () => host.querySelector('[data-gp-lyrics=preview] ol')
  const track = index => { pos = { ...pos, track: index }; refresh() }
  return { refresh, field, input, action, preview, track, position: () => pos,
    pending: () => pendingLyrics(host, archive.current.tree) }
}

it('keeps a rejected verse visible immediately and consumes it only after a successful retry', () => {
  const a = guitar(':4 0.1 r r r | :1 0.2')
  let refuse = true
  const { input, field, action, pending } = editor(a, 0, () => !refuse)
  input('lyricStart', 2)
  input('lyricText', '라')
  field('lyricText').focus()
  action('applyLyrics').click()
  expect(document.activeElement).toBe(field('lyricText'))
  expect(pending()).toBe(true)
  expect(a.canUndo).toBe(false)
  expect(field('lyricText').value).toBe('라')
  expect(field('lyricStart').value).toBe('2')
  expect(action('applyLyrics').disabled).toBe(false)
  refuse = false
  action('applyLyrics').click()
  expect(document.activeElement).toBe(field('lyricText'))
  expect(pending()).toBe(false)
  expect(word(open(a.current.bytes), 1, 0, 0)).toBe('라')
})

it('keeps separate drafts and cursor verses when switching between two parts and moving them', () => {
  const a = guitar(':4 0.1 0.1 r r | :1 0.2 \\track "B" \\instrument 25 :4 0.2 0.2 r r | :1 0.2')
  const { input, track, field, action, pending } = editor(a)
  input('lyricVerse', 2)
  input('lyricText', '가 나')
  expect(pending()).toBe(true)
  track(1)
  expect(field('lyricText').value).toBe('')
  input('lyricStart', 2)
  input('lyricText', '라')
  track(0)
  expect(field('lyricVerse').value).toBe('2')
  expect(field('lyricText').value).toBe('가 나')
  expect(field('lyricStart').value).toBe('1')
  expect(a.canUndo).toBe(false)
  a.edit(moveTrack(at, 1))
  track(0)
  expect(field('lyricText').value).toBe('라')
  expect(field('lyricStart').value).toBe('2')
  action('applyLyrics').click()
  expect(pending()).toBe(true)
  track(1)
  expect(field('lyricText').value).toBe('가 나')
  action('applyLyrics').click()
  expect(pending()).toBe(false)
  const saved = open(a.current.bytes)
  expect(word(saved, 1, 0, 0)).toBe('라')
  expect(beatIn(saved.current.score, { ...at, track: 1 }).lyrics[2]).toBe('가')
})

it('restores an unapplied verse only on undoing removal, keeping a replacement part blank', () => {
  const a = guitar(':4 0.1 r r r \\track "B" \\instrument 25 :4 0.2 r r r')
  const { input, track, field, pending } = editor(a)
  track(1)
  input('lyricText', '라')
  a.edit(removeTrack({ ...at, track: 1 }))
  a.edit(copyTrack(at, { name: 'B', empty: false }))
  track(1)
  expect(field('lyricText').value).toBe('')
  expect(pending()).toBe(false)
  a.undo()
  a.undo()
  track(1)
  expect(field('lyricText').value).toBe('라')
  expect(pending()).toBe(true)
})

it('offers recovery instead of replacing a new syllable from a different edit', () => {
  const a = guitar(':4 0.1 r r r')
  const { field, input, action } = editor(a)
  input('lyricText', '라')
  input('lyric', '다')
  action('annotate').click()
  expect(field('lyricText').value).toBe('다')
  expect(action('recoverLyrics').hidden).toBe(false)
  action('recoverLyrics').click()
  expect(field('lyricText').value).toBe('라')
  expect(word(a, 0, 0, 0)).toBe('다')
})

it('distributes, shifts and clears a verse through the text inspector and edits the printed words alone', () => {
  const a = guitar(':4 0.1 r 0.1 r | :4 0.1 r 0.1 r | :4 0.1 r 0.1 r')
  const { input, field, action, preview, position, refresh } = editor(a, 1)
  const original = a.current
  expect(field('lyricStart').valueAsNumber).toBe(2)
  input('lyricVerse', 4)
  input('lyricText', '[B]\n오-아 아+오')
  expect(preview().children).toHaveLength(3)
  expect(a.current).toBe(original)
  action('applyLyrics').click()
  expect(position()).toMatchObject({ bar: 1, beat: 0, voice: 0, staff: 0 })
  expect(field('lyricVerse').value).toBe('4')
  expect(word(a, 1, 0, 4)).toBe('오-')
  expect(word(a, 2, 0, 4)).toBe('아 오')
  input('lyricStart', 3)
  input('lyricText', '라 마')
  expect(preview().children).toHaveLength(4)
  expect(word(a, 1, 0, 4)).toBe('오-')
  action('applyLyrics').click()
  expect(position().bar).toBe(2)
  expect(word(a, 1, 0, 4)).toBe('')
  expect(word(a, 2, 2, 4)).toBe('마')
  input('verse', 4)
  expect(field('lyric').value).toBe('라')
  input('lyric', '오')
  action('annotate').click()
  expect(word(open(a.current.bytes), 2, 0, 4)).toBe('오')
  expect(field('lyricText').value).toBe('라 마')
  expect(action('printedLyrics').hidden).toBe(false)
  action('printedLyrics').click()
  expect(field('lyricText').value).toBe('오 마')
  action('resetLyrics').click()
  expect(field('lyricText').value).toBe('라 마')
  action('clearLyrics').click()
  expect(word(open(a.current.bytes), 2, 2, 4)).toBe('')
  a.undo()
  refresh()
  expect(word(a, 2, 0, 4)).toBe('오')
  expect(field('lyricStart').valueAsNumber).toBe(3)
})

it('keeps drafts separate and prevents an overflow or a bad start from reaching the archive', () => {
  const a = guitar(':4 0.1 r 0.1 r | :4 0.1 r 0.1 r')
  const { input, field, action, preview } = editor(a, 1)
  const before = a.current
  input('lyricText', '가 나 다')
  expect(action('applyLyrics').disabled).toBe(true)
  action('applyLyrics').click()
  expect(a.current).toBe(before)
  input('lyricVerse', 2)
  input('lyricText', '라')
  input('lyricVerse', 0)
  expect(field('lyricText').value).toBe('가 나 다')
  input('lyricStart', 0)
  expect(action('applyLyrics').disabled).toBe(true)
  input('lyricStart', 1)
  expect(preview().children).toHaveLength(3)
  expect(action('applyLyrics').disabled).toBe(false)
  input('lyricVerse', 2)
  expect(field('lyricText').value).toBe('라')
  input('lyricStart', 1)
  action('lyricCursor').click()
  expect(field('lyricStart').valueAsNumber).toBe(2)
  action('resetLyrics').click()
  expect(field('lyricText').value).toBe('')
  expect(a.canUndo).toBe(false)
  input('lyricText', '라')
  action('applyLyrics').click()
  input('lyricVerse', 0)
  expect(field('lyricText').value).toBe('가 나 다')
  expect(field('lyricStart').valueAsNumber).toBe(1)
  action('applyLyrics').click()
  expect(word(a, 1, 0, 0)).toBe('다')
  expect(word(a, 1, 0, 2)).toBe('라')
})

it('pages through the preview without interpreting lyrics as markup or clipping the last word', () => {
  const a = guitar(':16 0.1*16')
  const { input, action, preview } = editor(a)
  const body = ['<b>아</b>', ...Array(14).fill('오'), '음'].join(' ')
  input('lyricText', body)
  expect(preview().querySelector('b')).toBeNull()
  expect(preview().firstChild.textContent).toContain('<b>아</b>')
  const shown = preview().children.length
  action('lyricsNext').click()
  expect(preview().start).toBe(shown + 1)
  expect(action('lyricsNext').disabled).toBe(true)
  action('lyricsPrev').click()
  expect(preview().start).toBe(1)
  expect(a.dirty).toBe(false)
  action('applyLyrics').click()
  const copy = open(a.current.bytes)
  expect(word(copy, 0, 0, 0)).toBe('<b>아</b>')
  expect(word(copy, 0, 15, 0)).toBe('음')
})

it('loads the current track-dispatched word into the single-beat form before changing free text', () => {
  const a = guitar(':1 0.1')
  a.edit(tree => {
    const line = append(child(tree.row('Tracks', tree.order[0]), 'Lyrics'), 'Line')
    append(line, 'Text', '라')
    append(line, 'Offset', 0)
  })
  const { field, input, action } = editor(a)
  expect(field('lyric').value).toBe('라')
  input('text', '지시')
  action('annotate').click()
  expect(beatIn(open(a.current.bytes).current.score, at)).toMatchObject({ text: '지시', lyrics: ['라'] })
})

it('keeps an uncommitted verse across tempo and direction edits without restoring it over undo', () => {
  const a = guitar(':4 0.1 r 0.1 r')
  const { field, input, action, refresh } = editor(a)
  input('lyricText', '라 마')
  input('unit', '2')
  input('tempo', 96)
  action('tempo').click()
  expect(a.current.score.masterBars[0].tempoAutomations.some(row => row.value === 96)).toBe(true)
  expect(field('lyricText').value).toBe('라 마')
  input('text', '지시')
  action('annotate').click()
  expect(field('lyricText').value).toBe('라 마')
  expect(word(a, 0, 2, 0)).toBe('')
  action('applyLyrics').click()
  expect(word(a, 0, 2, 0)).toBe('마')
  a.undo()
  refresh()
  expect(field('lyricText').value).toBe('')
  expect(beatIn(a.current.score, at).text).toBe('지시')
})
