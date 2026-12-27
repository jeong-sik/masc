// Which kinds of its parts a draft is shown with, what each of them is called
// on the sheet, and that two drafts of one set lie at the same places there.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Cell, layOut, type Reach, WIDTHS } from '../src/parts/layout.ts'
import { rowsOf } from '../src/parts/rows.ts'
import { atRest, markOf, readMark, sheetOf, stateAt } from '../src/parts/sheet.ts'
import { attributeOf, isElement, nodesOf, pageOf } from '../src/tree.ts'

const BUTTON = { name: 'act-button', html: '<style>.act[data-tone="loud"] { font-weight: 700 }</style><button class="act {size}" data-tone="{tone}"><slot></slot></button>' }
const BOX = { name: 'check-box', html: '<label for="{id}"><input id="{id}" type="{type=checkbox}" name="{name}" checked="{checked}">{label}</label>' }
const MENU = { name: 'more-menu', html: '<button popovertarget="{id}">More</button><div popover id="{id}"><slot></slot></div>' }

const rows = (html: string, ...parts: readonly { readonly name: string; readonly html: string }[]) => rowsOf(pageOf(html), parts).rows.map(row => [markOf(row), row.at])

test('of the uses that differ in words, in numbers or in what has happened to them one stands for all', () => {
  assert.deepEqual(rows('<act-button>Save</act-button> <act-button>Save all 12</act-button>', BUTTON), [['act-button', 'e1']])
  // The one to which nothing has happened yet is shown at rest.
  assert.deepEqual(rows('<check-box label="Rye" checked></check-box><check-box label="Oats"></check-box>', BOX), [['check-box', 'e2']])
  assert.deepEqual(rows('<more-menu id="a"><p>One</p></more-menu><more-menu id="b"><p>One</p><p>Two</p></more-menu>', MENU), [['more-menu', 'e1']])
})

test('uses that somebody can tell apart by their look stand on the sheet each', () => {
  const page = `<act-button>Save</act-button><act-button size="small">Save</act-button><act-button tone="loud">Save</act-button><act-button><svg viewBox="0 0 8 8"></svg> Save</act-button>
    <check-box type="radio" label="Rye"></check-box><check-box label="Oats"></check-box>`
  assert.deepEqual(rows(page, BUTTON, BOX).map(([mark]) => mark), ['act-button', 'act-button:2', 'act-button:3', 'act-button:4', 'check-box', 'check-box:2'])
  // One that stands only in another part, and one that no page uses.
  assert.deepEqual(rows('<more-menu id="a"><check-box label="Rye"></check-box></more-menu>', BUTTON, BOX, MENU), [['act-button', undefined], ['check-box', 'e2'], ['more-menu', 'e1']])
})

test('a mark on the sheet says which part it is of, which kind, what the page gave it and what happens', () => {
  const marks = {
    'act-button': [undefined, 'act-button', 1, ''], 'act-button:2': [undefined, 'act-button', 2, ''], 'act-button:2:hover/e3': [undefined, 'act-button', 2, '/e3'], 'e9@seat-card:open/e2/e1': ['e9', 'seat-card', 1, '/e2/e1'],
  }
  for (const [mark, read] of Object.entries(marks)) assert.deepEqual(Object.values(readMark(mark) ?? {}), read, mark)
  for (const mark of ['e12', 'e12/e3', 'act-button:flying', 'act button', 'act-button"]', 'button', 'b.price', '']) assert.equal(readMark(mark), undefined, mark)
  assert.deepEqual(['act-button:2:hover/e3 > b', 'act-button'].map(mark => [stateAt(mark), atRest(mark)]), [['hover', 'act-button:2/e3 > b'], [undefined, 'act-button']])
})

test('a press in one cell of the sheet reaches nothing in another', () => {
  const html = '<more-menu id="more"><check-box id="rye" type="radio" name="corn" label="Rye"></check-box><check-box id="oats" type="radio" name="corn" label="Oats"></check-box></more-menu>'
  const { drawn, cells } = sheetOf({ html, lang: 'en', css: '', parts: [BOX, MENU], assets: new Map() })
  const all = [...nodesOf(pageOf(drawn))].filter(isElement), of = (name: string) => all.flatMap(e => attributeOf(e, name) ?? [])
  const ids = of('id'), goals = [...of('for'), ...of('popovertarget')]
  assert.equal(new Set(ids).size, ids.length)
  assert.ok(goals.length > cells.length && goals.every(id => ids.includes(id)))
  // In a menu two radios take the choice from each other, and from none beside it. There is one of its own kind in each other cell.
  const groups = Map.groupBy(all.filter(e => e.tagName === 'input').map(e => attributeOf(e, 'name')), name => name)
  assert.equal(groups.size, cells.length)
  assert.ok([...groups.values()].every(({ length }) => length <= 2))
})

test('two drafts of one set lie at the same places, though their parts are not equally high', () => {
  const SEATS = ['rest', 'hover', 'open'] as const, cells: readonly Cell[] = [0, 1, 2].flatMap(row => SEATS.map(seat => ({ row, seat })))
  /** A button, a smaller one, and a field with a list that opens below it. */
  const drawnWith = (heights: readonly number[], list: number) => {
    const reach = ({ row, seat }: Cell): Reach => ({ left: 0, top: 0, right: 180, bottom: heights[row]! + (row === 2 && seat === 'open' ? list : 0), full: 0 })
    return layOut(['act-button', 'act-button', 'pick-one'], cells, WIDTHS.map(() => cells.map(reach)))
  }
  const one = drawnWith([47, 31, 71], 120), other = drawnWith([51, 29, 72], 131), placesIn = ({ places }: typeof one) => places.map(({ x, y, width }) => [x, y, width])
  assert.deepEqual(placesIn(one), placesIn(other))
  assert.deepEqual([one.width, one.height, one.names], [other.width, other.height, other.names])
  // A state has one column over the whole sheet, and nothing lies over anything else.
  for (const [i, { x, y, reach }] of one.places.entries()) {
    assert.equal(x, one.places[i % SEATS.length]!.x)
    assert.ok(one.places.every((p, n) => n <= i || p.x >= x + reach.right || p.y >= y + reach.bottom))
  }
})
