/** The designs and questions of the page. The pictures are real drafts, by different makers; three of them are repairs
 *  and one took its colours from another. What the engine says of them is what it said. */
import type { Draft, Facet, Round, Shot, Since, Spot } from '@dash/workspaces/design-board/design-answers'
import { aDraft, aRound, type KeptDesign, type KeptFile } from '@dash/test-support/design-worker'
import kept from './files.json'
import edits from './changes.json'

type Kept = { sha: string; type: string; base64: string; width: number; height: number }
const all = kept as unknown as Record<string, Kept>
const bytesOf = (base64: string) => Uint8Array.from(atob(base64), letter => letter.charCodeAt(0))
export const files = new Map<string, KeptFile>(Object.values(all).map(one => [one.sha, { type: one.type, bytes: bytesOf(one.base64) }]))

const shots = (name: string, frames: readonly string[]): readonly Shot[] => frames.map(frame => {
  const { sha, width, height } = all[`${name}.${frame}`]!
  return { frame, width, height, picture: sha, glance: sha }
})
const HOUR = 3600
const now = Date.now() / 1000
const ago = (hours: number) => now - hours * HOUR

const bakery = (n: number, name: string, hours: number, more: Partial<Draft> = {}): Draft =>
  aDraft(n, shots(name, ['390', '1280']), { at: ago(hours), ...more })
/** Boxes of one size at these places. */
const boxes = (width: number, height: number, ...places: readonly (readonly [x: number, y: number])[]): [Spot, ...Spot[]] =>
  places.map(([x, y]) => ({ x, y, width, height })) as [Spot, ...Spot[]]
/** The days on which the shop is closed, in small and in large letters, and the lines about the days on which it is open. */
const PALE = { 390: boxes(38, 17, [52, 1579], [141, 1579], [230, 1579], [230, 1757]), 1280: boxes(38, 17, [133, 1095], [285, 1095], [437, 1095], [1047, 1095]) }
const PALE_LARGE = { 390: boxes(36, 38, [52, 1470], [140, 1470], [229, 1470], [230, 1648]), 1280: boxes(36, 38, [132, 988], [285, 988], [437, 988], [1048, 988]) }
const BROKEN = { 390: boxes(38, 66, [318, 1530], [52, 1708], [141, 1708]) }
const bread: readonly Draft[] = [
  bakery(1, 'dawn-1', 30, {
    note: '새벽 네 시, 문 열기 전의 빛', faults: 11,
    flaws: [{ check: 'cut', at: BROKEN }, { check: 'contrast', at: PALE }, { check: 'contrast.large', at: PALE_LARGE }],
    report: [
      'to fix',
      '  contrast 2.8, needs 3: "월" #9a8f7f on #f4f0e8 at ul.days > li:1 > b',
      '  contrast 2.8, needs 4.5: "쉽니다" #9a8f7f on #f4f0e8 at ul.days > li:1 > span',
      'fonts',
      '  "Pretendard" is only on this machine; elsewhere another font draws it',
    ],
    promises: [
      { text: '여는 날은 폰의 첫 화면에 보인다', verdict: 'broken', say: '390에서 1579px 아래에 있습니다.' },
      { text: '단추는 누르면 눌린 것처럼 보인다', verdict: 'not_measured', say: '누른 모습을 그리지 않았습니다.' },
      { text: '본문은 16px보다 작지 않다', verdict: 'kept', say: '가장 작은 본문이 19px입니다.' },
      { text: '빵 그림은 가게마다 다시 쓸 수 있는 부품이다', verdict: 'kept', say: '부품 하나로 그렸습니다.' },
    ],
  }),
  bakery(2, 'dough', 30, { note: '반죽을 만진 손', faults: 6, report: ['to fix', '  390: the page runs 890px past the right edge'] }),
  bakery(3, 'three', 30, { note: '여는 날 사흘만 크게' }),
  bakery(4, 'yeonnam', 30, { note: '골목 이름을 앞에', faults: 1, report: ['to fix', '  390: the page runs 890px past the right edge'] }),
  bakery(5, 'sixty', 30, { note: '하루에 굽는 예순 개' }),
  bakery(6, 'dawn-2', 27, {
    from: 1, note: '쉬는 날 글씨를 진하게', faults: 3, flaws: [{ check: 'cut', at: BROKEN }],
    report: ['to fix', '  390: "엽니다 · 60개" at e31 is broken over lines: it is 82px wide and has 38px there'],
  }),
  bakery(7, 'dawn-3', 26, { from: 6, note: '「60」을 크게' }),
  bakery(8, 'graft', 2, { from: 5, took: { colour: 'slow-bread/3' }, note: '사흘만 여는 시안의 파란색을 입힘' }),
]
const shown = (drafts: readonly Draft[], order: readonly number[]): Round['shown'] =>
  Object.fromEntries(order.map(n => [n, drafts.find(draft => draft.n === n)!.shots]))
const said = '쉬는 날이 안 보입니다. 더 진하게 해 주세요'
const big = '더 크게'
const tar = all.release!
const slowBread: KeptDesign = {
  design: 'slow-bread', brief: '사흘만 여는 연남동 사워도우 빵집', owner: 'bakery', frames: ['390', '1280'], readers: ['flour'],
  drafts: [...bread].reverse(),
  rounds: [
    aRound('slow-bread', 3, shown(bread, [8, 7, 5]), [8, 7, 5], { at: ago(0.15), differ: ['colour', 'type', 'space', 'shape'] }),
    aRound('slow-bread', 2, shown(bread, [5, 7]), [5, 7], {
      at: ago(25), question: '이제 어느 쪽이 가게 이름 같으세요?', differ: ['colour', 'type', 'scale', 'shape'],
      answer: { answer: 'this', draft: 7, because: ['scale'], words: '', who: 'operator', at: ago(24) },
    }),
    aRound('slow-bread', 1, shown(bread, [4, 1, 3, 2, 5]), [4, 1, 3, 2, 5], {
      at: ago(29), differ: ['colour', 'type', 'space', 'shape'],
      answer: { answer: 'this', draft: 1, because: ['colour', 'type'], words: '새벽에 문 여는 느낌이 좋습니다.', who: 'operator', at: ago(28) },
    }),
  ],
  pins: [
    { id: 101, draft: 1, frame: '390', x: 58, y: 1590, say: said, on: '쉽니다', at: ago(28.1) },
    { id: 102, draft: 1, frame: '1280', x: 140, y: 1108, say: said, on: '쉽니다', at: ago(28.1) },
    { id: 103, draft: 6, frame: '390', x: 42, y: 2016, say: big, on: '60', at: ago(26.6) },
    { id: 104, draft: 6, frame: '1280', x: 122, y: 1428, say: big, on: '60', at: ago(26.6) },
    { id: 105, draft: 7, frame: '390', x: 206, y: 226, say: '이대로 두세요', on: '오래 먹는 빵', at: ago(24.2) },
  ],
  releases: [
    { version: '1.0.1', draft: 7, kind: 'choice', at: ago(23.5), who: 'bakery', chosen: { who: 'operator', round: 2, at: ago(24) }, tar: tar.sha, bytes: 400_000 },
    { version: '1.0.0', draft: 7, kind: 'first', at: ago(25.6), who: 'bakery', chosen: null, tar: tar.sha, bytes: 400_000 },
  ],
}

function design(name: string, brief: string, owner: string, frames: readonly string[], drafts: readonly string[], round: {
  round: number; question: string; order: readonly number[]; differ: readonly Facet[]; hours: number
}): KeptDesign {
  const drawn = drafts.map((one, index) => aDraft(index + 1, shots(one, frames), { who: owner, at: ago(round.hours + 2 - index / 10) }))
  return {
    design: name, brief, owner, frames, drafts: [...drawn].reverse(),
    rounds: [aRound(name, round.round, shown(drawn, round.order), round.order, {
      question: round.question, differ: round.differ, who: owner, at: ago(round.hours),
    })],
  }
}
/** Real edits: the page before and after, and the places that the engine told of. */
type Edit = { frames: readonly { frame: string; before: readonly [number, number]; after: readonly [number, number] }[]; since: Since }
function edited(name: string, brief: string, note: string, hours: number): KeptDesign {
  const { frames, since } = (edits as unknown as Record<string, Edit>)[name]!
  const drawn = (n: 1 | 2) => frames.map(({ frame, before, after }): Shot => {
    const [width, height] = n === 1 ? before : after, { sha } = all[`${name}-${n}.${frame}`]!
    return { frame, width, height, picture: sha, glance: sha }
  })
  return {
    design: name, brief, owner: 'rye', frames: frames.map(({ frame }) => frame), rounds: [], since: { 2: since },
    drafts: [aDraft(2, drawn(2), { from: 1, who: 'rye', note, at: ago(hours) }), aDraft(1, drawn(1), { who: 'rye', at: ago(hours + 1) })],
  }
}
/** The way to the machine's own files, before the stand-in network takes its place. */
const read = globalThis.fetch.bind(globalThis)
/** Adds the largest question that can be asked. Its pictures are drawn by cost.mjs. */
export async function addTallest(): Promise<void> {
  for (const [name, one] of Object.entries(await (await read('tallest.json')).json() as Record<string, Kept>)) {
    all[name] = one
    files.set(one.sha, { type: one.type, bytes: bytesOf(one.base64) })
  }
  designs.push(design('tallest', '가장 긴 시안 다섯', 'desk', ['390', '1440'], ['tall-1', 'tall-2', 'tall-3', 'tall-4', 'tall-5'],
    { round: 1, question: '어느 쪽이 좋으세요?', order: [1, 2, 3, 4, 5], differ: ['colour'], hours: 3 }))
}
export const designs: KeptDesign[] = [
  slowBread,
  design('bread-shutter', '한 주를 셔터로 보여 주는 빵집 첫 화면', 'desk', ['1440'], ['list-a', 'list-b'],
    { round: 1, question: '글씨만 바꿨습니다. 어느 쪽이 빨리 읽히나요?', order: [2, 1], differ: ['type'], hours: 1 }),
  design('mulmaru', '국악 트리오 물마루의 공연 포스터', 'poster', ['1123x1588'], ['poster-a', 'poster-b', 'poster-c'],
    { round: 2, question: '멀리서도 눈에 띌 포스터를 골라 주세요.', order: [3, 1, 2], differ: ['colour', 'type', 'scale', 'space', 'shape', 'motion'], hours: 24 }),
  design('first-page', '예약부터 보이는 빵집 첫 화면', 'bakery', ['390', '1280'], ['three'],
    { round: 1, question: '이대로 내보내도 될까요?', order: [1], differ: [], hours: 55 }),
  edited('night', '밤에 도는 일의 하루 기록', '늦은 건수를 말로, 30초는 밤에만', 60),
  edited('laundry', '빨래방 포스터', '주소 줄을 뺌', 62),
  edited('wheel', '물레 공방 첫 화면', '처음부터 다시 짬', 64),
  edited('hut', '산장의 하루', '걷는 길을 앞에', 66),
]
