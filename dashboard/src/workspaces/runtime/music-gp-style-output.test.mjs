// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { renderScoreToSvgChunks, resolveAlphaTabThemePalette } from '../../components/common/alphatab-score'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { controls } from '../../../../tools/alphatex/studio-web/gp-print-controls.mjs'
import { gpPrintLayout, gpPrintPage } from '../../../../tools/alphatex/studio-web/gp-print-layout.mjs'
import { screenView } from '../../../../tools/alphatex/studio-web/gp-screen.mjs'
import { notationStyle, setStyle } from '../../../../tools/alphatex/studio-web/gp-stylesheet.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { notationBits } from '../../../../tools/alphatex/studio-web/gp-track-views.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const fullName = 'Acoustic', shortName = 'Ac'
const both = notationBits.standard | notationBits.tab
const open = bytes => openGpArchive(bytes, { engine, zip })
const performed = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
const glyph = symbol => String.fromCodePoint(engine.model.MusicFontSymbol[symbol])
const words = root => [...root.querySelectorAll('text')]
const contains = (root, symbol) => words(root).some(text => text.textContent.includes(glyph(symbol)))
const slanted = text => !!text.closest('g[transform*="rotate"]')

// Apply to the archive and then reopen the bytes. Neither renderer receives
// the selected form values, only the score that survived writing the copy.
function fixture() {
  const source = open('\\track "' + fullName + '" \\instrument 25 :1 0.1 | :1 0.1 ' +
    '\\track "Second" \\instrument 25 :1 0.2 | :1 0.2')
  source.edit(setTrack(at, { shortName, notation: both }))
  source.edit(setTrack({ ...at, track: 1 }, { shortName: 'Sc', notation: both }))
  const bytes = source.current.bytes.slice()
  const heard = performed(source)
  return (changes, chord = false) => {
    const editor = open(bytes)
    if (chord) editor.edit(setChord(at, { name: 'Em', strings: [0, 0, 0, 2, 2, -1], showFingering: false }))
    const style = notationStyle(editor.current.score)
    const next = { ...style, globalDisplayTuning: false, ...changes }
    if (Object.keys(next).some(key => style[key] !== next[key])) editor.edit(setStyle(next))
    const saved = open(editor.current.bytes)
    expect(performed(saved)).toEqual(heard)
    expect(source.current.bytes).toEqual(bytes)
    return saved.current
  }
}

function display(current, ensemble) {
  const view = screenView(engine, current, 0, 'score-tab', {
    parts: ensemble ? 'all' : 'active', flow: 'page', layout: '1', zoom: 100, numbers: true, tabRhythm: 'Automatic',
  })
  const fragments = renderScoreToSvgChunks(engine, view.score, 1100, 'score-tab',
    resolveAlphaTabThemePalette(null), 0, undefined, () => {}, undefined, view)
  const page = document.createElement('div')
  page.innerHTML = fragments.join('')
  return page
}

function print({ score, tree }, ensemble) {
  const tracks = ensemble ? [0, 1] : [0]
  const form = controls(document.createElement('dialog'), { tree, score, tracks, track: 0 }, () => {})
  const options = { ...form.options(), layout: '1', paper: 'A3' }
  const book = gpPrintLayout(engine, score, options, tree)
  const music = document.createDocumentFragment()
  for (let i = 0; i < book.pages.length; ++i) {
    const page = gpPrintPage(book, options, i)
    // The paper rectangle and the %TRACKS% footer are independent of
    // barline height and the name policy on each system.
    expect(page.querySelector('[data-page-text="footer"]').textContent)
      .toBe(ensemble ? 'Acoustic · Second' : fullName)
    music.append(...page.querySelectorAll('[data-first-bar]'))
  }
  expect([...music.children].map(system => system.dataset.firstBar)).toEqual(['1', '2'])
  return music
}

for (const render of [display, print]) {
  it(render.name + ' follows the part and score policies, first and subsequent system names and orientations', () => {
    const saved = fixture()
    const policy = {
      singleTrackTrackNamePolicy: 2, multiTrackTrackNamePolicy: 0,
      firstSystemTrackNameMode: 0, otherSystemsTrackNameMode: 1,
      firstSystemTrackNameOrientation: 0, otherSystemsTrackNameOrientation: 1,
    }
    const names = (document, ensemble) => words(render(document, ensemble))
      .filter(text => [fullName, shortName].includes(text.textContent))
      .map(text => [text.textContent, slanted(text)])
    const first = saved(policy)
    expect(names(first, false)).toEqual([[fullName, false], [shortName, true]])
    expect(names(first, true)).toEqual([])
    const swapped = saved({ ...policy, singleTrackTrackNamePolicy: 0, multiTrackTrackNamePolicy: 2,
      firstSystemTrackNameMode: 1, otherSystemsTrackNameMode: 0,
      firstSystemTrackNameOrientation: 1, otherSystemsTrackNameOrientation: 0 })
    expect(names(swapped, false)).toEqual([])
    expect(names(swapped, true)).toEqual([[shortName, true], [fullName, false]])
  })

  it(render.name + ' draws dynamics and moves tuning from the header onto the six TAB strings', () => {
    const saved = fixture()
    const tuning = render(saved({ hideDynamics: false, globalDisplayTuning: true, tuningDisplayMode: 0 }))
    const inline = render(saved({ hideDynamics: true, globalDisplayTuning: true, tuningDisplayMode: 1 }))
    const hidden = render(saved({ hideDynamics: true, globalDisplayTuning: false, tuningDisplayMode: 1 }))
    expect(contains(tuning, 'DynamicForte')).toBe(true)
    expect(contains(inline, 'DynamicForte')).toBe(false)
    const pitches = root => words(root).map(n => n.textContent).filter(s => ['E', 'B', 'G', 'D', 'A'].includes(s))
    expect(pitches(inline)).toEqual(['E', 'B', 'G', 'D', 'A', 'E'])
    expect(pitches(tuning)).toEqual([])
    expect(pitches(hidden)).toEqual([])
    expect(tuning.textContent).toContain('Standard Tuning')
    expect(inline.textContent).not.toContain('Standard Tuning')
    expect(hidden.textContent).not.toContain('Standard Tuning')
  })

  it(render.name + ' places the chord grid above the score and at the beat independently', () => {
    const saved = fixture()
    const grids = (top, inline) => {
      const score = saved({ globalDisplayChordDiagramsOnTop: top, globalDisplayChordDiagramsInScore: inline }, true)
      const page = render(score)
      const cross = glyph('FretboardX')
      return words(page).flatMap(text => [...text.textContent]).filter(symbol => symbol === cross).length
    }
    expect(grids(false, false)).toBe(0)
    expect(grids(true, false)).toBe(1)
    expect(grids(false, true)).toBe(1)
    expect(grids(true, true)).toBe(2)
  })

  it(render.name + ' groups similar instruments, separates systems and extends the barline between staves', () => {
    const saved = fixture()
    const separate = render(saved({ bracketExtendMode: 0, useSystemSignSeparator: false, extendBarLines: false }), true)
    const grouped = render(saved({ bracketExtendMode: 2, useSystemSignSeparator: true, extendBarLines: true }), true)
    expect(contains(separate, 'BracketTop')).toBe(false)
    expect(contains(grouped, 'BracketTop')).toBe(true)
    expect(contains(separate, 'SystemDivider')).toBe(false)
    expect(contains(grouped, 'SystemDivider')).toBe(true)
    // Keep brackets off so the longest vertical stroke is a barline,
    // not the bracket connecting the guitar staves.
    const linked = render(saved({ bracketExtendMode: 0, useSystemSignSeparator: false, extendBarLines: true }), true)
    const barHeight = root => Math.max(...[...root.querySelectorAll('rect')].map(rect => {
      const width = Number(rect.getAttribute('width')), height = Number(rect.getAttribute('height'))
      return width < height ? height : 0
    }))
    expect(barHeight(separate)).toBeGreaterThan(0)
    expect(barHeight(linked)).toBeGreaterThan(barHeight(separate))
  })
}
