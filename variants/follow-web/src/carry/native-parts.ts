// The parts of a design as components for apps. The page is put together once
// more, with signs in what its places give their parts, and is read beside the
// one that was drawn.
import { HOLE } from '../built.ts'
import { compose } from '../compose.ts'
import type { LayoutBox } from '../eyes/layout.ts'
import type { Part } from '../expand.ts'
import type { Loss } from '../loss.ts'
import { camel, naming, typeFor } from '../native/code.ts'
import * as COMPOSE from '../native/compose/code.ts'
import { NAMES as WIDGETS } from '../native/flutter/code.ts'
import { openGifts, signedIn } from '../native/gifts.ts'
import { ACTION, type Named, parted, usesIn } from '../native/parts.ts'
import type { Described } from '../native/places.ts'
import * as REACT_NATIVE from '../native/react-native/code.ts'
import { type Node, type Screen, turned, withEach } from '../native/screen.ts'
import { WORDS as SWIFT_WORDS } from '../native/swift/code.ts'
import * as SWIFT from '../native/swift/names.ts'
import { SCREEN_JSON } from '../native/tree.ts'
import { isElement, nodesOf } from '../tree.ts'
import { type Component, type Components, partAt } from './components/part.ts'

/** The page as its author wrote it, and the parts that it is built from. */
export interface Source { readonly sheet: string; readonly lang: string; readonly parts: readonly Part[]; readonly components: Components }

/** What the words in these attributes are for: a length or a picture, or something to read or to find. Those in all others name how something looks. */
const SHAPES = new Set(['style', 'src', 'srcset', 'poster', 'width', 'height']), SAID = new Set(['alt', 'aria-controls', 'aria-describedby', 'aria-label', 'aria-labelledby', 'data-meant', 'datetime', 'for', 'href', 'id', 'name', 'placeholder', 'title', 'value'])
function describedIn(component: Component, components: Components): Described {
  const { about, holes, slots, tree } = component, looks = new Set<string>(), shapes = new Set<string>()
  for (const node of nodesOf(tree)) if (isElement(node)) {
    const inner = partAt(components, node), its = inner && describedIn(inner, components)
    for (const { name, value } of node.attrs) for (const [, hole = ''] of value.matchAll(HOLE)) {
      if (its ? its.shapes.has(name) : SHAPES.has(name)) shapes.add(hole.toLowerCase())
      else if (its ? its.looks.has(name) : !SAID.has(name)) looks.add(hole.toLowerCase())
    }
  }
  return { about, holes, slots, looks, shapes }
}

/** What a component cannot be called, and what it cannot call something that it is given. Dart has more of these, and gets other names for them by itself. */
const TAKEN = new Set([...SWIFT.NAMES, ...REACT_NATIVE.NAMES, ...COMPOSE.NAMES]), WORDS = new Set([...SWIFT_WORDS, ...REACT_NATIVE.WORDS, ...REACT_NATIVE.SHARED, ...COMPOSE.WORDS, ACTION, ...'children isTall isWide key modifier onChange onClick onPress ref style testID told'.split(' ')])
/** Dart has no other letters for the name of a class, and a release has none for that of a file. */
const PLAIN = /^[\x21-\x7e]+$/
const namedIn = (design: string): Named => {
  // Each has a file, and no release takes two whose names differ in nothing but a capital.
  const own = new Set(['Screen', 'Content', 'Preview'].map(what => `${typeFor(design)}${what}`.toLowerCase()))
  return {
    typeFor: called => { const name = typeFor(called.split(/\s+/).filter(word => PLAIN.test(word)).join(' ')); return TAKEN.has(name) || own.has(name.toLowerCase()) ? `${name}View` : name },
    valueFor: called => { const name = camel(called) ?? 'text'; return WORDS.has(name) ? `${name}Text` : name },
  }
}

/** The screen for Flutter, which has a widget by many a name that a part can have, such as TabBar. There such a part has the name of the design before its own, as the screen has. Every other app calls it what it is. */
export function forFlutter(screen: Screen, design: string): Screen {
  const { components } = screen, known = new Set(components.flatMap(({ name, part }) => (WIDGETS.has(name) ? [part] : []))), once = naming()
  if (!known.size) return screen
  for (const { name, part } of components) if (!known.has(part)) once(name)
  const names = new Map(components.map(({ name, part }) => [name, known.has(part) ? once(`${typeFor(design)}${name}`) : name]))
  const turn = (node: Node): Node => { const { use, ...all } = withEach(node, turn); return (use ? { ...all, use: { ...use, ...(use.is === undefined ? {} : { is: names.get(use.is)! }) } } : all) as Node }
  const called = turned(screen, turn)
  return { ...called, components: called.components.map(one => ({ ...one, name: names.get(one.name)! })) }
}

/** `readAs` reads boxes as a screen that knows where its parts stand. */
export function inParts({ sheet, lang, parts, components }: Source, layout: LayoutBox, design: string, readAs: (layout: LayoutBox, uses: ReadonlyMap<string, string>) => { readonly screen: Screen; readonly lost: readonly Loss[] }): { readonly screen: Screen; readonly lost: readonly Loss[] } {
  const { signs, read } = openGifts(), { drawn, parts: { built } } = compose({ html: sheet, lang, css: '', parts, assets: new Map() }, signs), uses = usesIn(built), { screen, lost } = readAs(layout, uses)
  const { layout: signed, ...signing } = signedIn(layout, drawn), described = new Map(parts.flatMap(({ name }) => { const its = components.get(name); return its ? [[name, describedIn(its, components)] as const] : [] }))
  const { screen: made, lost: left } = parted(screen, { ...signing, read, screen: readAs(signed, uses).screen }, built, described, namedIn(design))
  return { screen: made, lost: [...lost, ...left.map(one => ({ in: SCREEN_JSON, ...one }))] }
}
