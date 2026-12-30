import assert from 'node:assert/strict'
import { test } from 'node:test'
import { toNumber } from '../src/share.ts'
import { verdictOf } from '../src/verdict.ts'
import { idsIn } from './ids.ts'
import { drawing, start } from './program.ts'

test('a colour that sRGB has no room for is drawn as the engine reads it', drawing, async t => {
  const { told, hello, draft } = await start(t)
  await hello()
  const foundation = await told({ ask: 'read', text: 'foundation a\ncolour\n  sea = oklch(0.6 0.2 200)\nkeep area(sea) >= 90%' })
  const { bounds } = await told({ ask: 'draw', draft: { ...await draft('<style>body{background:var(--sea)}</style><p>글</p>'), foundation, order: ['sea'] }, frames: ['390'], brief: '' })
  const [reading] = bounds.find(b => b.text === 'area(sea) >= 90%')!.readings
  assert.ok(reading && toNumber(reading.value) > 0.9, reading?.say)
})

test('what is pressed is measured as a finger finds it, on a phone alone', drawing, async t => {
  const { told, hello, draft } = await start(t)
  await hello()
  const foundation = await told({ ask: 'read', text: 'foundation a\nkeep touch >= 44px' })
  /** Whether the promise is kept, the shortest side, and the ids of what is told to be shorter than it says. */
  const judge = async (html: string) => {
    const { bounds } = await told({ ask: 'draw', draft: { ...await draft(html), foundation }, frames: ['390', '1440'], brief: '' }), bound = bounds.find(b => b.text === 'touch >= 44px')!
    const [reading, ...others] = bound.readings, { kind } = verdictOf(bound, bound.readings), { idOf } = idsIn(html)
    assert.deepEqual(others, [])
    return { kind, least: toNumber(reading!.value), ids: [...reading!.say.matchAll(/(e\d+) \(/g)].map(([, mark]) => idOf(mark)).sort() }
  }
  const large = `<button id="book" style="width:120px;height:44px">예약하기</button>
    <p>쉬는 날은 <a id="within" href="#a">공지</a>에 적어요.</p>
    <p><a id="picture" href="#a"><svg width="80" height="60" role="img" aria-label="식빵"><path d="M0 0h80v60H0z"/></svg></a></p>
    <label id="high" style="display:flex;align-items:center;min-height:48px"><input id="tick" type="checkbox"> 문자로 받기</label>`
  assert.deepEqual(await judge(large), { kind: 'kept', least: 44, ids: ['book'] })
  const { kind, least, ids } = await judge(`${large}
    <ul><li><a id="alone" href="#a" style="font-size:10px">이용 약관</a></li></ul>
    <p><a id="dotted" href="#a">길 찾기</a> ·</p>
    <input type="radio" style="position:absolute;opacity:0" id="unseen"><label id="low" for="unseen" style="display:block;height:24px">토요일</label>
    <p style="margin:200px 0">수량 <button id="less" style="width:28px;height:28px">-</button> 2</p>`)
  assert.deepEqual([kind, ids], ['broken', ['alone', 'dotted', 'less', 'low']])
  assert.ok(least < 24, `${least}`)
})
