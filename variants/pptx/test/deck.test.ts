import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Deck, deck, type Slide } from '../src/carry/slides/deck.ts'
import { coloursOf, type Named, paint, type Rooms, type Theme, told } from '../src/carry/slides/theme.ts'
import { tag, text, whole } from '../src/carry/slides/xml.ts'
import { zip } from '../src/carry/slides/zip.ts'
import { named, readXml, tiesOf, unzip } from './opened.ts'

const HOSTILE = `<a:t> & "5 > 3" 'so'\n\t]]> &amp; \u0001\u000b\ufffe\ud800 \u{1f35e}`
/** What XML has no place for is left out of it. */
const TAMED = HOSTILE.replace(/[\u0001\u000b\ufffe\ud800]/g, '')
const rooms = (...all: readonly (readonly [string, number])[]): Rooms => new Map(all)

const voice = (size: number) => ({ faces: { latin: 'Archivo', asian: 'Hahmlet' }, size })
const theme: Theme = { name: HOSTILE, ...coloursOf({ ground: 'FFFFFF', words: rooms(['111111', 9]), shapes: rooms(), links: rooms() }, []), named: [{ name: HOSTILE, colour: '111111' }], title: voice(4200), text: voice(1700) }
const LOAF = Buffer.from('a loaf'), ROLL = Buffer.from('a roll')
const showing = (name: string, pictures: readonly Buffer[]): Slide => ({
  name, draw: ties => ({ ground: tag('a:solidFill', {}, paint(theme, { colour: 'FFFFFF', alpha: 1 })), shapes: pictures.map(data => tag('p:pic', { is: data.toString(), at: ties.picture({ data, type: 'png' }), leads: ties.link('https://slow.example/?a=1&b=2') })) }),
})
const slow: Deck = { title: HOSTILE, width: 12_192_000, height: 6_858_000, lang: 'ko', theme, slides: [showing('loaf', [LOAF, ROLL, LOAF]), showing(HOSTILE, [ROLL])] }

test('files come out of a zip as they were, and the same files make the same bytes', () => {
  const files = [['[Content_Types].xml', 'x'.repeat(70_000)], ['a/none', ''], ['a/loaf.txt', '느린빵']].map(([name = '', data = '']) => ({ name, data: Buffer.from(data) }))
  assert.deepEqual([...unzip(zip(files))], files.map(f => [f.name, f.data]))
  assert.ok(zip(files).equals(zip(files)))
  assert.ok(deck(slow).equals(deck(slow)))
})

test('a presentation leads from its beginning to each of its parts, and says what each one is', () => {
  const files = unzip(deck(slow)), found = new Set<string>(), left = ['']
  for (let part = left.pop(); part !== undefined; part = left.pop()) for (const { to, outside } of tiesOf(files, part).values()) {
    if (outside || found.has(to)) continue
    assert.ok(files.has(to), `${part} leads to ${to}, which is not there`)
    found.add(to); left.push(to)
  }
  const isPart = (name: string) => name !== '[Content_Types].xml' && !name.endsWith('.rels')
  assert.deepEqual([...found].sort(), [...files.keys()].filter(isPart).sort())
  const types = readXml(files.get('[Content_Types].xml')!), defaults = named(types, 'Default').map(t => t.says.Extension), own = named(types, 'Override').map(t => t.says.PartName)
  for (const name of files.keys()) if (name !== '[Content_Types].xml') assert.ok(own.includes(`/${name}`) || (defaults.includes(name.split('.').at(-1)) && !name.endsWith('.xml')), `nothing says what ${name} is`)
  assert.equal(new Set(own).size, own.length)
})

test('a slide refers to its own pictures, and one that is shown often lies in the file once', () => {
  const files = unzip(deck(slow)), [first = '', second = ''] = [...files.keys()].filter(name => /slides\/slide\d+\.xml$/.test(name))
  for (const [slide, count] of [[first, 3], [second, 1]] as const) {
    const ties = tiesOf(files, slide), pictures = named(readXml(files.get(slide)!), 'p:pic')
    assert.equal(pictures.length, count)
    for (const { says } of pictures) {
      assert.equal(files.get(ties.get(says.at!)!.to)!.toString(), says.is)
      assert.deepEqual(ties.get(says.leads!), { kind: 'hyperlink', to: 'https://slow.example/?a=1&b=2', outside: true })
    }
  }
  assert.equal([...files.keys()].filter(name => name.includes('/media/')).length, 2)
})

test('no word of a design breaks the file, and none of them changes', () => {
  const files = unzip(deck(slow)), xml = [...files].filter(([name]) => !name.includes('/media/')).map(([, data]) => readXml(data))
  assert.deepEqual(xml.flatMap(part => named(part, 'dc:title')).map(e => e.text), [TAMED])
  assert.ok(xml.some(part => named(part, 'p:cSld').some(e => e.says.name === TAMED)))
  assert.deepEqual(xml.flatMap(part => named(part, 'a:custClr')).map(e => e.says.name), [TAMED])
  assert.equal(readXml(whole(tag('a:t', {}, text(`${HOSTILE}  `)))).text, `${TAMED}  `)
  // A length that was reckoned wrong would only be seen in PowerPoint.
  for (const wrong of [NaN, Infinity, 0.5]) assert.throws(() => tag('a:off', { x: wrong }), /x of a:off/)
})

test('the ground and most words are the first colours of a theme, whichever of them is lighter', () => {
  const NAVY = '10192B', CREAM = 'F6EFE2', LAMP = 'FFBE5A', words = (ink: string) => rooms([LAMP, 20], [ink, 900])
  const night = coloursOf({ ground: NAVY, words: words(CREAM), shapes: rooms([LAMP, 500]), links: rooms() }, []), day = coloursOf({ ground: CREAM, words: words(NAVY), shapes: rooms([LAMP, 500]), links: rooms([LAMP, 3]) }, [])
  for (const { colours } of [night, day]) assert.deepEqual([colours.dk1, colours.lt1, colours.accent1], [NAVY, CREAM, LAMP])
  assert.deepEqual([night.dark, day.dark], [true, false])
  // On both of them a slide speaks of its ground and its words, so that a change of the theme reaches it.
  const role = (theme: typeof night, colour: string) => readXml(whole(paint(theme, { colour, alpha: 1 }))).says.val
  assert.deepEqual([night, day].map(t => [NAVY, CREAM, LAMP].map(colour => role(t, colour))), [['bg1', 'tx1', 'accent1'], ['tx1', 'bg1', 'accent1']])
  assert.deepEqual([night.colours.hlink, day.colours.hlink], [CREAM, LAMP])
  // Nobody has written a word yet.
  assert.equal(coloursOf({ ground: NAVY, words: rooms(), shapes: rooms(), links: rooms() }, []).colours.lt1, 'FFFFFF')
})

test('a theme has the colours that were decided, by how much is seen of them, and tells of those without a place', () => {
  const COLOURS = ['CC2200', '22AA00', '0022CC', 'AA00AA', '00AAAA', 'AA7700', '7700AA'], decided: Named[] = [['paper', 'FFFFFF'], ['ink', '111111'], ['card', 'FFFFFF'], ...COLOURS.map((colour, i) => [`c${i}`, colour])].map(([name = '', colour = '']) => ({ name, colour }))
  const { colours, dark } = coloursOf({ ground: 'FFFFFF', words: rooms(['111111', 900]), shapes: rooms(['7700AA', 50], ['0022CC', 40], ['ABCDEF', 999]), links: rooms() }, decided)
  // One that is only drawn, and that nobody decided, takes no place from them.
  assert.deepEqual([colours.accent1, colours.accent2, colours.accent3, colours.accent6], ['7700AA', '0022CC', 'CC2200', '00AAAA'])
  assert.ok(!Object.values(colours).includes('ABCDEF'))
  const says = told({ colours, named: decided })
  assert.match(says, /paper is Light 1, ink is Dark 1, card is Light 1/)
  assert.match(says, /no place left for c5,/)
  const drawn = readXml(whole(paint({ colours, dark }, { colour: 'ABCDEF', alpha: 0.255 })))
  assert.deepEqual([drawn.name, drawn.says.val, drawn.inside[0]?.says.val], ['a:srgbClr', 'ABCDEF', '25500'])
})
