// Design Studio as a whole: the real worker, its real engine and a browser, with
// this program in the place of masc. Two Keepers draw as Keepers do. What they
// are told lies in the folder --out for somebody to read, in transcript.txt in
// the order of the calls and beside it one file for each.
//
//   node whole/host.ts --worker FILE --package FOLDER --out FOLDER
import { cpSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { DAY, NIGHT, stamp } from './pictures.ts'
import {
  begin, call, carried, check, designCalled, drawn, end, engineLives, goesOut, host, inPieces, keeps, newest, note, offers, operate, part, patiently, type Draft, type Pin, refused, room,
  sha256, shared, stays, summed, takes, type Told, whole, worker,
} from './play.ts'
import { running, staying, under, until } from './worker.ts'

const HARU = 'haru', MINARI = 'minari'
const ISLAND = 'island-post', LONG = 'long-list', NOTICE = 'island-notice'
const file = (name: string) => readFileSync(join(import.meta.dirname, 'design', name), 'utf8')
const at = (n: number, design = ISLAND) => `${design}/${n}`

// -- The folder that Keepers share, and something beside it that is not theirs. --

mkdirSync(join(shared, 'deep'), { recursive: true })
writeFileSync(join(shared, 'stamp.png'), stamp(DAY))
writeFileSync(join(shared, 'deep/stamp.png'), stamp(NIGHT))
writeFileSync(join(shared, 'drawing.svg'), '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9"><circle cx="4" cy="4" r="4"/></svg>')
writeFileSync(join(room, 'secret.png'), stamp(NIGHT))
symlinkSync(join(room, 'secret.png'), join(shared, 'link.png'))

// -- What the Keepers write. --

/** The character between its two paragraphs ends a line for many programs, and not in JSON. */
const BRIEF = '느티섬 우편취급국의 하루를 한 장에 보여 주세요. 배가 하루 네 번 오고, 편지는 10시 배와 15시 배로만 나갑니다. '
  + '창구는 9시부터 16시까지 열고 12시부터 13시에는 닫습니다. 보는 사람은 배를 기다리는 주민과 하루 묵는 손님입니다.\u2028우표는 창구에서만 팝니다.'
const PAGE = file('page.html'), CANDLE = '🕯'
const DRAW = {
  design: ISLAND, brief: BRIEF, page: PAGE, foundation: file('foundation.txt'),
  parts: { 'boat-row': file('boat-row.html'), 'desk-sign': file('desk-sign.html') },
  pictures: [{ name: 'stamp.png', file: 'stamp.png' }], note: '배 시간을 차례로 세웠습니다',
}
const MEND = {
  draft: at(1), note: '휴대폰에서 제목이 넘치지 않고, 빨간 줄의 작은 글씨가 읽힙니다', see: ['390', '1440'],
  page: [
    { in: 'boat-row', old: 'color: var(--ink-soft); ', new: '' },
    { old: '편지는 하루 두 번, 10시 배와 15시 배로 나갑니다.', new: '편지는 10시 배와 15시 배로만 나갑니다.' },
  ],
  foundation: 'title.size = text.size * (2.5..5)    because 휴대폰에서도 한 줄에 선다\nnote.size = text.size * 0.85',
}
/** Its styles decide everything, so nothing is asked of the engine before it is kept. */
const notice = (words: string) => ({
  design: NOTICE, brief: '배가 안 뜨는 날 창구 앞에 붙일 한 장', note: words,
  page: `<style>main{padding:32px;background:#f4f1e6;color:#1c2433;font:20px/1.6 sans-serif}h1{font-size:44px;line-height:1.1}</style><main><h1>${words}</h1><p>편지도 하루 기다립니다.</p></main>`,
})
const THINGS = [CANDLE, '🐚', '⛴️', '📮', '🧺', '👩‍🌾', '🇰🇷'], POST = ['소포', '등기', '엽서', '신문']
/** One line of more bytes than an answer holds. Its heading is cut inside the candle where an outline quotes it. */
const LONG_PAGE = '<style>h1{font:600 26px/1.3 sans-serif}ol{columns:11em;padding:0;list-style:none;font:15px/1.7 sans-serif}</style>'
  + `<h1>${'섬'.repeat(39)}${CANDLE} 온 것</h1><p>배가 뜨지 않는 날에는\u2028소포도 창구에서 기다립니다.</p>`
  + `<ol>${Array.from({ length: 700 }, (_, i) => `<li>${i + 1}. ${THINGS[i % THINGS.length]!.repeat(1 + (i % 3))} ${POST[i % POST.length]}</li>`).join('')}</ol>`

// -- The play. --

let right = 2, night = 5, outline = ''
await begin()
const asks = offers('design_show'), board = offers('lane_operator')
/** What only a worker says that has a board. */
const SAID = board ? ['answers', 'pins'] : []

await part('A Keeper who has never drawn here', async () => {
  await call('how-to-draw', HARU, 'design_read', {})
})

await part('The first draft', async () => {
  await keeps('first', HARU, 'design_draw', DRAW, ISLAND)
  await drawn('first', HARU, ISLAND, 1)
  await stays('first-again', HARU, 'design_draw', DRAW)
  await stays('first-again-both-frames', HARU, 'design_draw', { ...DRAW, see: ['390', '1440'] })
  await stays('first-again-no-picture', HARU, 'design_draw', { ...DRAW, see: [] })
  await call('first-report', HARU, 'design_read', { of: at(1), what: 'report' })
})

await part('Drafts that cannot be kept', async () => {
  const letters = { ...DRAW, design: 'island-letters' }, picture = (name: string, path: string) => ({ ...letters, pictures: [{ name, file: path }] })
  const wrong: Record<string, object> = {
    'draw-name': { ...DRAW, design: 'Island Post' },
    'draw-no-brief': { design: 'island-letters', page: '<h1>느티섬</h1>' },
    'draw-blank-page': { ...letters, page: ' ' },
    'draw-picture-not-there': picture('stamp.png', 'stamps.png'),
    'draw-picture-svg': picture('drawing.svg', 'drawing.svg'),
    'draw-picture-above': picture('stamp.png', '../secret.png'),
    'draw-picture-whole-path': picture('stamp.png', join(room, 'secret.png')),
    'draw-picture-link': picture('stamp.png', 'link.png'),
    'draw-picture-name': picture('우표.png', 'stamp.png'),
    'draw-part-name': { ...letters, parts: { Row: '<li>{what}</li>' } },
    'draw-frame-px': { ...letters, frames: ['390px'] },
    'draw-frame-word': { ...letters, frames: ['mobile'] },
    'draw-see': { ...letters, see: ['768'] },
    'draw-lang': { ...letters, lang: 'korean' },
    'draw-foundation-begins-wrong': { ...letters, foundation: 'colour\n  paper = #fff\n  ink = #000' },
    'draw-foundation-of-nothing': { ...letters, foundation: at(99) },
    'draw-from-nothing': { design: ISLAND, from: 99, page: PAGE },
  }
  for (const [name, args] of Object.entries(wrong)) await refused(name, HARU, 'design_draw', args)
})

await part('Edits that cannot be kept', async () => {
  const swap = (old: string, by: string) => ({ page: [{ old, new: by }] })
  const wrong: Record<string, object> = {
    'edit-not-there': swap('편지는 하루 세 번', '편지는 하루 두 번'),
    // The first sixty units of it are quoted, and the sixtieth is one half of the candle.
    'edit-not-there-half-a-candle': swap(`${'섬'.repeat(59)}${CANDLE}${'배'.repeat(9)}`, ''),
    'edit-not-there-line-separator': swap('배가 안 뜨면\u2028편지도', '편지도'),
    'edit-stands-in-a-part': swap('<time>{at}</time>', '<time>{at}에</time>'),
    'edit-stands-twice': swap('편지가 나갑니다', '편지 배가 뜹니다'),
    'edit-no-element': { page: [{ remove: 'e99' }] },
    'edit-no-part': { page: [{ in: 'boat-line', old: '{at}', new: '{when}' }] },
    'edit-second-is-wrong': { page: [{ old: '한 시간 쉽니다', new: '한 시간 쉬어요' }, { old: '우체통', new: '우편함' }] },
    'edit-closes-too-much': { page: [{ put: '</header><p>끝</p>', where: 'after', of: 'e4' }] },
    'edit-changes-nothing': swap('한 시간 쉽니다', '한 시간 쉽니다'),
    'edit-without-a-change': {},
    'edit-see': { ...swap('한 시간 쉽니다', '한 시간 쉬어요'), see: ['768'] },
    'edit-draft-not-there': { ...swap('한 시간 쉽니다', '한 시간 쉬어요'), draft: at(99) },
    'edit-of-a-design': { ...swap('한 시간 쉽니다', '한 시간 쉬어요'), draft: ISLAND },
    'edit-line-unreadable': { foundation: 'title.size == 40px\ntext.size = 16pt' },
    'edit-drops-what-is-not-there': { foundation: 'drop title.colour' },
    'edit-needs-what-is-not-there': { foundation: 'ink.soft = mix(ink, papr, 35%)' },
    'edit-circle': { foundation: 'paper = mix(ink.soft, accent, 10%)' },
    'edit-name-without-a-heading': { foundation: 'glow = #ffcc00' },
    'edit-takes-from-nothing': { take: { colour: at(99) } },
  }
  await engineLives('edits that are refused', async () => {
    for (const [name, args] of Object.entries(wrong)) await refused(name, HARU, 'design_edit', { draft: at(1), ...args })
  })
})

await part('The edit that is right, one that breaks something, and one by elements', async () => {
  right = await keeps('mend', HARU, 'design_edit', MEND, ISLAND)
  await drawn('mend', HARU, ISLAND, right)
  await stays('mend-again', HARU, 'design_edit', MEND)
  await call('mend-report', HARU, 'design_read', { of: at(right), what: 'report' })
  await keeps('breaks', HARU, 'design_edit', { draft: at(right), foundation: 'text.size = 22px..24px\nkeep sizes <= 2', note: '글씨를 키웠습니다', see: ['390'] }, ISLAND)
  await keeps('by-elements', HARU, 'design_edit', {
    draft: at(right), see: ['390'],
    page: [{ move: 'e12', where: 'first', of: 'e2' }, { put: '<p class="note">12시부터 13시에는 창구를 닫습니다.</p>', where: 'last', of: 'e2' }, { remove: 'e9' }],
  }, ISLAND)
})

await part('Another direction, and what drafts take from each other', async () => {
  night = await keeps('night', HARU, 'design_draw', { design: ISLAND, from: right, page: file('night.html'), foundation: file('night.txt'), note: '밤에 다음 배 시간 하나만 크게' }, ISLAND)
  await drawn('night', HARU, ISLAND, night)
  await keeps('take-colour', HARU, 'design_edit', { draft: at(right), take: { colour: at(night) }, see: ['390'] }, ISLAND)
  await keeps('take-type-and-scale', HARU, 'design_edit', { draft: at(right), take: { type: at(night), scale: at(night) }, foundation: 'title.size = text.size * (2.2..4)', see: ['1440'] }, ISLAND)
  await keeps('wear', HARU, 'design_draw', { design: ISLAND, from: right, page: PAGE, foundation: at(night), note: '낮 화면에 밤 색' }, ISLAND)
  const plain = await keeps('no-foundation', HARU, 'design_draw', { design: ISLAND, page: notice('느티섬 우편취급국').page, note: '토대 없이' }, ISLAND)
  await refused('take-from-no-foundation', HARU, 'design_edit', { draft: at(right), take: { colour: at(plain) } })
  await keeps('first-line-of-a-foundation', HARU, 'design_edit', { draft: at(plain), foundation: 'colour\n  ink = #123a5c' }, ISLAND)
})

await part('One name for two things', async () => {
  // Only written down: what the Keeper hears of it is to be read.
  const design = 'clash', brief = '느티섬 배표 한 장', page = '<style>h1{font-size:var(--title-size)}</style><h1>느티섬 배표</h1>', small = 'foundation clash\nscale\n  title.size = 24px'
  await call('two-names-in-one-foundation', HARU, 'design_draw', { design, brief, page, foundation: `${small}\n  title-size = 64px` })
  const one = await keeps('one-name', HARU, 'design_draw', { design, brief, page, foundation: small }, design)
  await call('two-names-by-an-edit', HARU, 'design_edit', { draft: at(one, design), foundation: 'scale\n  title-size = 64px', see: ['390'] })
  await call('two-names-read', HARU, 'design_read', { of: at(await newest(design), design), what: 'foundation' })
  await call('two-pictures-of-one-name', HARU, 'design_draw', {
    design, brief, page: '<img src="asset:boat.png" alt="우표">', pictures: [{ name: 'boat.png', file: 'stamp.png' }, { name: 'boat.png', file: 'deep/stamp.png' }],
  })
})

await part('A page and a foundation full of mistakes', async () => {
  const design = 'mistakes', brief = '느티섬 배표를 예약하는 화면', page = file('mistakes.html')
  await keeps('mistakes', HARU, 'design_draw', { design, brief, page }, design)
  await keeps('foundation-unreadable', HARU, 'design_draw', {
    design, page, from: 1,
    foundation: 'foundation mistakes\ncolour\n  paper = #fffff\n  ink = darkblue\n  glaze = mix(ink, papr, 20%)\nscale\n  text.size = 16pt\nkeep contrast(ink, paper) > 7',
  }, design)
  await call('foundation-unreadable-look', HARU, 'design_look', { of: [at(2, design)] })
  await call('foundation-unreadable-draft', HARU, 'design_read', { of: at(2, design) })
  await keeps('foundation-half-mended', HARU, 'design_edit', { draft: at(2, design), foundation: 'paper = #ffffff\ntext.size = 16px' }, design)
  await keeps('foundation-mended', HARU, 'design_edit', {
    draft: at(3, design), see: ['390'], foundation: 'drop keep contrast(ink, paper) > 7\nink = #123a5c\nglaze = mix(ink, paper, 20%)\nkeep contrast(ink, paper) >= 7',
  }, design)
})

await part('A long page full of emoji', async () => {
  const of = at(1, LONG)
  await engineLives('emoji that are cut', async () => {
    await keeps('long', HARU, 'design_draw', { design: LONG, brief: '섬에 온 우편물 목록', page: LONG_PAGE }, LONG)
    await drawn('long', HARU, LONG, 1)
    await whole('long-outline', HARU, { of, what: 'outline' })
  })
  check('a long page reads as it was sent', await whole('long-page', HARU, { of, what: 'page' }) === LONG_PAGE)
  await whole('long-report', HARU, { of, what: 'report' })
  await call('long-draft', HARU, 'design_read', { of })
  const inside = Buffer.from(LONG_PAGE).indexOf(Buffer.from('⛴')) + 1
  const { text } = await call('long-from-inside-a-letter', HARU, 'design_read', { of, what: 'page', from: inside })
  check('a piece begins with a whole letter', LONG_PAGE.includes(text.split('\n')[1]!.slice(0, 30)), text.slice(0, 200))
  await refused('long-behind-its-end', HARU, 'design_read', { of, what: 'page', from: 10_000_000 })
})

await part('Everything that can be read', async () => {
  const of = at(right), mended = PAGE.replace(MEND.page[1]!.old, MEND.page[1]!.new)
  await call('read-designs', HARU, 'design_read', {})
  await call('read-design', HARU, 'design_read', { of: ISLAND })
  await call('read-draft', HARU, 'design_read', { of })
  check('an edited page reads as it was sent', await whole('read-page', HARU, { of, what: 'page' }) === mended)
  const foundation = await whole('read-foundation', HARU, { of, what: 'foundation' })
  await whole('read-parts', HARU, { of, what: 'parts' })
  outline = await whole('read-outline', HARU, { of, what: 'outline' })
  check('a brief reads as it was sent', await whole('read-brief', HARU, { of: ISLAND, what: 'brief' }) === BRIEF)
  for (const what of SAID) await call(`read-${what}-of-nobody`, HARU, 'design_read', { of: ISLAND, what })
  await call('read-element', HARU, 'design_read', { of: `${of}#e4` })
  await call('read-element-that-is-a-part', HARU, 'design_read', { of: `${of}#e8` })
  await call('read-element-in-a-part', HARU, 'design_read', { of: `${of}#e8/e1` })
  const wrong: Record<string, object> = {
    'read-no-element': { of: `${of}#e99` }, 'read-inside-no-part': { of: `${of}#e4/e1` }, 'read-no-draft': { of: at(99) }, 'read-no-design': { of: 'island-boat' },
    'read-no-release': { of: `${ISLAND}@1.0.0` }, 'read-no-address': { of: '섬 우편' }, 'read-brief-of-a-draft': { of, what: 'brief' },
    'read-page-of-a-design': { of: ISLAND, what: 'page' }, 'read-page-of-nothing': { what: 'page' }, 'read-from-of-no-text': { of, from: 40 },
  }
  for (const [name, args] of Object.entries(wrong)) await refused(name, HARU, 'design_read', args)
  const sent = await keeps('foundation-sent-back', HARU, 'design_draw', { design: ISLAND, from: right, page: PAGE, foundation, see: [] }, ISLAND)
  check('a foundation that is sent back reads the same', await whole('foundation-sent-back-read', HARU, { of: at(sent), what: 'foundation' }) === foundation)
})

await part('Everything that can be looked at', async () => {
  const of = [at(right)]
  const looks: Record<string, object> = {
    'look': { of }, 'look-wide': { of, frame: '1440' }, 'look-large': { of, scale: 2 }, 'look-other-frame': { of, frame: '1080x1350' }, 'look-dark': { of, frame: '390 dark' },
    'look-element': { of, at: 'e4' }, 'look-element-large-and-wide': { of: [`${at(right)}#e4`], frame: '1440', scale: 2 }, 'look-element-in-a-part': { of: [`${at(right)}#e8/e1`] },
    'look-two': { of: [at(1), at(right)] }, 'look-two-elements': { of: [at(1), at(right)], at: 'e4', frame: '1440' }, 'look-six': { of: [1, 2, 3, 4, 5, 6].map(n => at(n)) },
    'look-one-of-two-is-not-there': { of: [`${at(right)}#e4`, `${at(night)}#e99`] }, 'look-no-element': { of, at: 'e99' }, 'look-long': { of: [at(1, LONG)] },
  }
  for (const [name, args] of Object.entries(looks)) await call(name, HARU, 'design_look', args)
  const wrong: Record<string, object> = {
    'look-at-a-design': { of: [ISLAND] }, 'look-no-draft': { of: [at(99)] }, 'look-frame-word': { of, frame: 'mobile' }, 'look-no-mark': { of, at: 'h1' },
    'look-two-marks': { of: [`${at(right)}#e4`], at: 'e5' },
  }
  for (const [name, args] of Object.entries(wrong)) await refused(name, HARU, 'design_look', args)
})

// -- A person is asked. --

interface Request { readonly kind: string; readonly request_id: string; readonly keeper?: string; readonly questions?: readonly { readonly question_id: string; readonly choices: readonly { readonly choice_id: string }[] }[] }

async function waiting(name: string): Promise<readonly Request[]> {
  const answer = await host<{ readonly requests: readonly Request[] }>('lane_host_requests', {})
  note(name, 'lane_host_requests', answer)
  return answer.requests
}

async function deliver(name: string, { request_id }: Request, result: object): Promise<boolean> {
  const answer = await host<{ readonly accepted: boolean }>('lane_host_result', { request_id, result })
  note(name, 'lane_host_result', { request_id, result, answer })
  return answer.accepted
}

const skipped = { kind: 'skipped' }, chose = (id: string) => ({ kind: 'chose', choice_ids: [id] }), wrote = (text: string) => ({ kind: 'wrote', text })
/** What masc tells of an answer that a person gave on the dashboard. What they said nothing about is skipped. */
const answered = ({ questions = [] }: Request, said: Readonly<Record<string, object>>) => ({
  status: 'answered', responder: { display_name: '정미', actor_id: 'person-1' }, answered_at: Date.now() / 1000,
  answers: questions.map(({ question_id }) => ({ question_id, response: said[question_id] ?? skipped })),
})

async function onlyAsked(name: string): Promise<Request> {
  const asked = (await waiting(name)).filter(request => request.kind === 'ask')
  check(`${name}: one question waits`, asked.length === 1, asked.length)
  return asked[0]!
}

if (asks) await part('A person is asked', async () => {
  const ask = { design: ISLAND, drafts: [right, night, 6], question: '배를 기다리는 사람에게 어느 쪽이 먼저 읽히나요?', decides: 'look' }
  await stays('show', HARU, 'design_show', ask)
  const one = await onlyAsked('asked')
  check('a question names the Keeper that asked', one.keeper === HARU, one.keeper)
  await stays('show-again', HARU, 'design_show', ask)
  check('the same question is asked once', (await onlyAsked('asked-again')).request_id === one.request_id)
  const why = one.questions?.find(question => question.question_id === 'why')?.choices[0]?.choice_id
  const answer = answered(one, { which: chose(at(night)), why: why === undefined ? skipped : chose(why), words: wrote(`밤에도 잘 보여요 ${CANDLE}\u2028\n우표 그림은 조금 더 크게요`) })
  check('an answer is taken', await deliver('answered', one, answer))
  check('an answer is taken once', !(await deliver('answered-again', one, answer)))
  check('an answered question waits no more', !(await waiting('nobody-waits')).length)
  await call('answers', HARU, 'design_read', { of: ISLAND, what: 'answers' })

  await stays('show-one', HARU, 'design_show', { design: ISLAND, drafts: [night], question: '이대로 붙여도 될까요?', decides: 'look' })
  await stays('show-instead', HARU, 'design_show', { design: ISLAND, drafts: [right, night], question: '어느 쪽 제목이 배 위에서도 읽히나요?', decides: 'look' })
  for (const request of (await waiting('one-taken-back')).filter(r => r.kind === 'withdraw_ask')) check('a withdrawal is taken', await deliver('withdrawn', request, { status: 'withdrawn' }))
  const three = await onlyAsked('the-third')
  const back = { design: ISLAND, withdraw: 3, because: '정미 님이 선착장에서 말로 답했습니다' }
  await stays('take-back', HARU, 'design_show', back)
  await stays('take-back-again', HARU, 'design_show', back)
  // The person was quicker.
  for (const request of (await waiting('taken-back')).filter(r => r.kind === 'withdraw_ask')) await deliver('answered-before-it-was-withdrawn', request, { status: 'already_answered' })
  check('an answer counts that came before the withdrawal', await deliver('answered-in-words', three, answered(three, { which: wrote('둘 다 배 위에서는 안 읽혀요') })))
  await call('answers-of-two', HARU, 'design_read', { of: ISLAND, what: 'answers' })

  await stays('show-one-again', HARU, 'design_show', { design: ISLAND, drafts: [night], question: '이대로 붙여도 될까요?', decides: 'look' })
  const single = await onlyAsked('asked-for-one')
  check('an answer is taken to a single draft', await deliver('answered-for-one', single, answered(single, { which: chose(at(night)) })))
  await stays('show-in-vain', HARU, 'design_show', { design: ISLAND, drafts: [1, night], question: '어느 쪽이 우체국 같아요?', decides: 'look' })
  check('a question is over that masc could not ask', await deliver('not-allowed', await onlyAsked('asked-in-vain'), { status: 'not_allowed', reason: 'a manual Attach has no installation to ask from' }))
  await call('answers-and-one-in-vain', HARU, 'design_read', { of: ISLAND, what: 'answers' })

  await refused('take-back-answered', HARU, 'design_show', { ...back, withdraw: 1 })
  await refused('take-back-nothing', HARU, 'design_show', { ...back, withdraw: 9 })
  await refused('show-no-draft', HARU, 'design_show', { design: ISLAND, drafts: [99], question: '어때요?', decides: 'look' })
  await refused('show-what-is-not-drawn', HARU, 'design_show', { design: 'mistakes', drafts: [2], question: '어때요?', decides: 'look' })
  await refused('show-half', HARU, 'design_show', { design: ISLAND, drafts: [night] })
  check('nobody waits any more', !(await waiting('nobody-waits-again')).length)
})

await part('Another Keeper', async () => {
  const edit = { draft: at(right), page: [{ old: '창구를 닫습니다', new: '문을 닫습니다' }], see: ['390'] }, ask = { design: ISLAND, drafts: [1, right], question: '제목은 어느 쪽이 나아요?', decides: 'look' }
  await call('outside-designs', MINARI, 'design_read', {})
  await call('outside-design', MINARI, 'design_read', { of: ISLAND })
  await refused('outside-draft', MINARI, 'design_read', { of: at(right) })
  await refused('outside-look', MINARI, 'design_look', { of: [at(right)] })
  await refused('outside-edit', MINARI, 'design_edit', edit)
  await refused('outside-draw', MINARI, 'design_draw', { design: ISLAND, brief: '섬 우체국', page: '<h1>섬 우체국</h1>' })
  await refused('outside-foundation', MINARI, 'design_draw', { design: 'island-shop', brief: '섬 가게', page: '<h1>섬 가게</h1>', foundation: at(right) })
  if (asks) await refused('outside-show', MINARI, 'design_show', ask)
  if (board) {
  const door = (enabled: boolean) => operate({ kind: 'reader', design: ISLAND, keeper: MINARI, enabled })
  note('let-in', 'lane_operator', await door(true))
  await call('inside-designs', MINARI, 'design_read', {})
  await call('inside-design', MINARI, 'design_read', { of: ISLAND })
  await keeps('inside-edit', MINARI, 'design_edit', edit, ISLAND)
  await stays('inside-show', MINARI, 'design_show', ask)
  await stays('inside-show-by-the-other', HARU, 'design_show', ask)
  const theirs = await onlyAsked('asked-by-another')
  check('a question names the Keeper that asked it first', theirs.keeper === MINARI, theirs.keeper)
  check('an answer is taken that picks no draft', await deliver('answered-alike', theirs, answered(theirs, { which: chose('alike') })))
  note('let-out', 'lane_operator', await door(false))
  await refused('outside-again', MINARI, 'design_read', { of: at(right) })
  }

  await keeps('bakery', MINARI, 'design_draw', {
    design: 'slow-bread', brief: '나흘 쉬고 사흘 여는 동네 빵집의 첫 화면. 목요일부터 토요일까지 열고, 손님은 여는 날을 먼저 봅니다.',
    page: file('bakery.html'), foundation: file('bakery.txt'), see: ['390', '1440'],
  }, 'slow-bread')
  await drawn('bakery', MINARI, 'slow-bread', 1)
  await call('bakery-draft', MINARI, 'design_read', { of: 'slow-bread/1' })
})

if (board) await part('What the operator sees, and says at places of a picture', async () => {
  note('board', 'lane_operator', await operate({ kind: 'board' }))
  const design = await designCalled(ISLAND)
  note('design', 'lane_operator', design)
  note('lanes', 'lane_observe', await host('lane_observe', { binding: { sources: [] }, sources: [] }))

  // The board says which picture somebody pointed at. Without it nobody can say later what lay there.
  const pictures = new Map<string, string>()
  for (const called of [ISLAND, LONG]) for (const { n, shots } of (await designCalled(called))?.drafts ?? []) for (const { frame, picture } of shots) if (frame === '390') pictures.set(at(n, called), picture)
  const pin = async (name: string, place: { design?: string, draft?: number, x: number, y: number, say: string }) => {
    const { design: pinned = ISLAND, draft = right, ...there } = place
    const { status, result } = await operate<Pin>({ kind: 'pin', design: pinned, draft, frame: '390', picture: pictures.get(at(draft, pinned)), ...there })
    note(name, 'lane_operator', { place, status, result })
    return { status, ...result }
  }
  const [, from, to, top, bottom] = /^\s*e4 h1 {2}x(\d+)-(\d+)%? y(\d+)-(\d+)/m.exec(outline) ?? []
  check('the outline tells where the heading is', bottom !== undefined, outline.slice(0, 400))
  await engineLives('pins', async () => {
    const heading = { x: Math.round(((Number(from) + Number(to)) / 2) * 3.9), y: Math.round((Number(top) + Number(bottom)) / 2), say: '이 이름은 조금 더 작아도 됩니다' }
    const one = await pin('pin-heading', heading)
    check('a pin says what it lies on', one.mark === 'e4', one.mark)
    check('the same pin is kept once', (await pin('pin-heading-again', heading)).id === one.id)
    await pin('pin-ground', { x: 2, y: 2, say: `여기는 비어 있어도 좋아요\u2028그대로 두세요 ${CANDLE}` })
    // The words of this heading are quoted up to the middle of the candle.
    await pin('pin-half-a-candle', { design: LONG, draft: 1, x: 40, y: 12, say: '제목이 너무 길어요' })
    check('a pin beside the picture is refused', (await pin('pin-outside', { x: 5000, y: 2, say: '여기요' })).status === 'failed_before_effect')
    await call('pins', HARU, 'design_read', { of: ISLAND, what: 'pins' })
    await call('pins-of-a-draft', HARU, 'design_read', { of: at(right) })
    await call('pins-half-a-candle', HARU, 'design_read', { of: LONG, what: 'pins' })
    note('unpin', 'lane_operator', await operate({ kind: 'unpin', design: ISLAND, id: one.id }))
    await call('pins-one-less', HARU, 'design_read', { of: ISLAND, what: 'pins' })
  })

  const shot = design!.drafts.find(draft => draft.n === right)!.shots[0]!
  check('a picture comes whole to the operator', sha256(await inPieces(shot.picture)) === shot.picture)
})

// -- What only the newer workers take. --

const FIRST = `${ISLAND}@1.0.0`
/** The files of the first release. */
let wentOut: ReadonlyMap<string, Buffer> | undefined
if (offers('design_release')) await part('A draft goes out', async () => {
  // A person chose this one, so every Keeper can give it out.
  const one = await goesOut('release', MINARI, { draft: at(night), note: '선착장 게시판에 붙일 판' })
  wentOut = one.files
  check('the first release is 1.0.0', one.about.version === '1.0.0', one.about.version)
  check('a release says who chose its draft', one.about.story.some(line => line.startsWith('정미 chose it in round ')), one.about.story.join('\n'))
  check('a picture goes out as it was sent', !!one.files.get('pictures/stamp.png')?.equals(stamp(DAY)), [...one.files.keys()].join(' '))
  check('the same draft is the same release', (await goesOut('release-again', HARU, { draft: at(night) })).tar.equals(one.tar))
  await refused('release-that-nobody-chose', MINARI, 'design_release', { draft: at(right) })
  await refused('release-no-draft', HARU, 'design_release', { draft: at(99) })
  const { about } = await goesOut('release-another', HARU, { draft: at(right) })
  check('another draft is another version', about.version !== '1.0.0', about.version)
  check('a release says that nobody chose its draft', about.story.includes('Nobody has chosen it.'), about.story.join('\n'))

  await call('read-release', MINARI, 'design_read', { of: FIRST })
  check('the page of a release reads as it was sent', await whole('read-release-page', MINARI, { of: FIRST, what: 'page' }) === file('night.html'))
  for (const path of ['DESIGN.md', 'release.json', 'tokens.json', 'pictures/stamp.png']) await call('read-release-file', MINARI, 'design_read', { of: FIRST, file: path })
  await refused('read-release-no-file', MINARI, 'design_read', { of: FIRST, file: 'DESIGN.txt' })
  await call('read-releases', MINARI, 'design_read', { what: 'releases' })
  await call('read-releases-of-a-design', MINARI, 'design_read', { of: ISLAND, what: 'releases' })
  note('design-with-releases', 'lane_operator', await designCalled(ISLAND))
  note('lanes-with-releases', 'lane_observe', await host('lane_observe', { binding: { sources: [] }, sources: [] }))
})

await part('An element inside a part', async () => {
  const design = 'boat-times', of = at(1, design)
  await keeps('rows', HARU, 'design_draw', { design, brief: '배 시간을 표로 보여 주세요', page: '<table><tbody><boat-time at="09:00">첫 배</boat-time></tbody></table>', parts: { 'boat-time': '<tr><td>{at}</td><td><slot></slot></td></tr>' } }, design)
  await drawn('rows', HARU, design, 1)
  const told = await call('read-inside-a-part', HARU, 'design_read', { of: `${of}#boat-time/e2` })
  if (told.refused && told.text.includes('is not an address')) return console.log('  this worker does not read inside a part')
  check('a cell is read by its place in the part', told.text.includes('<td>{at}</td>'), told.text.slice(0, 400))
  await refused('read-inside-no-such-part', HARU, 'design_read', { of: `${of}#boat-tide/e2` })
  await refused('read-no-element-inside-a-part', HARU, 'design_read', { of: `${of}#boat-time/e99` })
  await refused('look-inside-a-part', HARU, 'design_look', { of: [`${of}#boat-time/e2`] })
})

const POSTER = 'boat-poster', PAPER = { draft: at(1, POSTER), print: { size: 'A3', bleed: '3mm' } }
if (takes('design_release', PAPER)) await part('A sheet for print', async () => {
  await keeps('poster', HARU, 'design_draw', { design: POSTER, brief: '선착장 게시판에 붙일 포스터', page: notice('내일 첫 배는 10시입니다').page, frames: ['1080x1350'] }, POSTER)
  await drawn('poster', HARU, POSTER, 1)
  await goesOut('poster-release', HARU, { draft: at(1, POSTER) })
  // An engine that prints takes the first one. Another one refuses it, and what the Keeper hears then is to be read.
  if ((await patiently('poster-for-paper', HARU, 'design_release', PAPER)).refused) console.log('  this engine does not print')
  else {
    const { files } = await goesOut('poster-for-paper-again', HARU, PAPER)
    check('a sheet goes out for print', [...files.keys()].some(path => path.startsWith('print/')), [...files.keys()].join(' '))
  }
  await refused('poster-for-no-paper', HARU, 'design_release', { ...PAPER, print: { size: '큰 종이' } })
})

const ALONE = { design: 'post-colours', brief: '느티섬 우편취급국의 색과 글자부터 고릅니다', foundation: file('foundation.txt') }
if (takes('design_draw', ALONE)) await part('A foundation before its page', async () => {
  const { design } = ALONE
  await keeps('alone', HARU, 'design_draw', ALONE, design)
  await drawn('alone', HARU, design, 1)
  await call('alone-draft', HARU, 'design_read', { of: at(1, design) })
  const { files } = await goesOut('alone-release', HARU, { draft: at(1, design) })
  check('a foundation goes out as its specimen', files.has('specimen.html') && !files.has('page.html'), [...files.keys()].join(' '))
  await keeps('alone-with-a-page', HARU, 'design_draw', { design, from: 1, page: notice('느티섬 우편취급국').page }, design)
  await drawn('alone-with-a-page', HARU, design, 2)
  check('and then as a page', (await goesOut('alone-with-a-page-release', HARU, { draft: at(2, design) })).files.has('page.html'))
  await refused('neither-page-nor-foundation', HARU, 'design_draw', { design: 'nothing-yet', brief: '아직 아무것도 없습니다' })
})

const looksAt = async (looks: Readonly<Record<string, object>>) => {
  for (const [name, args] of Object.entries(looks)) { const { text, pictures } = await patiently(name, HARU, 'design_look', args); check(`${name}: shows one picture`, pictures.length === 1, text.slice(0, 400)) }
}
if (takes('design_look', { of: [at(1)], state: 'hover' })) await part('Other looks at a draft', async () => {
  const form = 'boat-ticket', ticket = [at(1, form)], of = [at(right)]
  await keeps('form', HARU, 'design_draw', { design: form, brief: '배표를 예약하는 칸', page: file('ticket.html') }, form)
  await drawn('form', HARU, form, 1)
  await looksAt({
    ...Object.fromEntries(['hover', 'focus', 'pressed', 'open', 'checked', 'disabled', 'wrong'].map(state => [`state-${state}`, { of: ticket, state }])),
    ...Object.fromEntries(['long', 'short', 'empty', 'many', 'large'].map(stress => [`stress-${stress}`, { of, stress }])),
    'stress-of-an-element': { of, at: 'e4', stress: 'long' }, 'moments': { of: ticket, moments: [0, 150, 600] },
    'cases': { of: ticket, cases: [{ state: 'wrong' }, { state: 'disabled' }, { stress: 'long' }, { stress: 'large' }] },
  })
  const still = await patiently('moments-of-a-still-page', HARU, 'design_look', { of, moments: [0, 150] })
  check('a page on which nothing moves says so', !still.refused && still.pictures.length === 0 && still.text.includes('nothing moves'), still.text.slice(0, 400))
  const wrong: Record<string, object> = {
    'two-at-a-time': { of, state: 'hover', stress: 'long' }, 'moments-of-two': { of: [at(1), at(right)], moments: [0] },
    'a-case-of-nothing': { of, cases: [{ at: 'e4' }] }, 'thirteen-moments': { of, moments: Array.from({ length: 13 }, (_, i) => i * 100) },
  }
  for (const [name, args] of Object.entries(wrong)) await refused(name, HARU, 'design_look', args)
})

const FAR = { of: [at(1), at(right), at(night)], far: true }
if (takes('design_look', FAR)) await part('Drafts from far', async () => {
  const of = [at(right)]
  await looksAt({ 'far': FAR, 'far-wide': { of, frame: '1440', far: true } })
  await refused('far-with-an-element', HARU, 'design_look', { of, at: 'e4', far: true })
})

interface Spot { readonly x: number; readonly y: number; readonly width: number; readonly height: number }
interface Marked { readonly n: number; readonly shots: readonly { readonly frame: string }[]; readonly flaws: readonly { readonly check: string; readonly at: Readonly<Record<string, readonly Spot[]>> }[] }
type Moved = Readonly<Record<string, { readonly was: readonly Spot[]; readonly is: readonly Spot[] }>>
const since = (draft: number) => ({ kind: 'since', design: ISLAND, draft })
if (takes('lane_operator', { action: since(right) })) await part('Where something is wrong, and what an edit changed', async () => {
  const { result: { drafts } } = await operate<{ readonly drafts: readonly Marked[] }>({ kind: 'design', design: 'mistakes' }), first = drafts.find(draft => draft.n === 1)!
  note('flaws', 'lane_operator', first.flaws)
  check('what is wrong on a page has its places on its pictures', first.flaws.some(flaw => Object.keys(flaw.at).length > 0) && first.flaws.every(flaw => Object.keys(flaw.at).every(frame => first.shots.some(shot => shot.frame === frame))), JSON.stringify(first.flaws).slice(0, 400))
  const mended = await operate<{ readonly changed: Moved; readonly unasked: Moved }>(since(right))
  note('since', 'lane_operator', mended)
  check('an edit has its places on both pictures', mended.status === 'confirmed' && Object.values(mended.result.changed).some(({ was, is }) => was.length > 0 && is.length > 0), JSON.stringify(mended).slice(0, 400))
  check('the first draft was made of no other', (await operate(since(1))).status === 'failed_before_effect')
})

if (offers('design_import')) await part('What was made elsewhere', async () => {
  const brief = '느티섬 우편취급국의 옛 화면에서 시작합니다'
  const imported = async (name: string, design: string, source: object) => {
    const args = { design, brief, ...source }, told = await patiently(name, HARU, 'design_import', args)
    check(`${name}: makes one draft`, !told.refused && await newest(design) === 1, told.text.slice(0, 400))
    if (told.refused) return
    await drawn(name, HARU, design, 1)
    await stays(`${name}-again`, HARU, 'design_import', args)
    await call(`${name}-draft`, HARU, 'design_read', { of: at(1, design) })
    const foundation = await whole(`${name}-foundation`, HARU, { of: at(1, design), what: 'foundation' })
    await whole(`${name}-losses`, HARU, { of: at(1, design), what: 'losses' })
    // Tokens of others keep the name of their group before their own.
    check(`${name}: names the ground and the letters`, /^ *([\w-]+\.)*paper +=/m.test(foundation) && /^ *([\w-]+\.)*ink +=/m.test(foundation), foundation.slice(0, 600))
  }
  const old: Record<string, string> = { page: 'old.html', css: 'old.css', tokens: 'old-tokens.json', tailwind: 'old-tailwind.css', 'design.md': 'old-DESIGN.md' }
  for (const [from, name] of Object.entries(old)) await imported(`import-${from}`, `old-${from.replace('.', '-')}`, { from, text: file(name) })
  writeFileSync(join(shared, 'old.css'), file('old.css'))
  await imported('import-file', 'old-file', { from: 'css', file: 'old.css' })
  // What went out of here comes back.
  const ours = (path: string): string => { const text = wentOut?.get(path)?.toString(); check(`${path} went out`, text !== undefined); return text ?? '' }
  await imported('import-our-css', 'our-css', { from: 'css', text: ours('foundation.css') })
  await imported('import-our-tokens', 'our-tokens', { from: 'tokens', text: ours('tokens.json') })
  await imported('import-our-design.md', 'our-design-md', { from: 'design.md', text: ours('DESIGN.md') })
  // This one has no values of its own, and what is refused says where those stand.
  const told = await refused('import-our-tailwind', HARU, 'design_import', { design: 'our-lines', brief, from: 'tailwind', text: ours('tailwind.css') })
  check('import-our-tailwind: it says which file has them', /another file|foundation\.txt/.test(told.text), told.text)
  // The lines are taken as they were written.
  await keeps('our-lines', HARU, 'design_draw', { design: 'our-lines', brief, foundation: ours('foundation.txt') }, 'our-lines')

  const picture = { design: 'old-stamp', from: 'picture', file: 'stamp.png' }
  await patiently('import-picture', HARU, 'design_import', picture)
  const { text } = await stays('import-picture-again', HARU, 'design_import', picture)
  check('a picture gives colours to choose from', /#[\da-f]{6}\b/i.test(text), text)
  const none = { design: 'old-none', brief }, css = file('old.css')
  const wrong: Record<string, object> = {
    'import-picture-as-text': { design: 'old-none', from: 'picture', text: css }, 'import-both': { ...none, from: 'css', text: css, file: 'old.css' }, 'import-neither': { ...none, from: 'css' },
    'import-above': { ...none, from: 'css', file: '../secret.png' }, 'import-unreadable': { ...none, from: 'tokens', text: '{"paper": ' }, 'import-no-brief': { design: 'old-none', from: 'css', text: css },
  }
  for (const [name, args] of Object.entries(wrong)) await refused(name, HARU, 'design_import', args)
})

// -- Programs that end. --

const now = () => { const found = running(worker); if (!found) throw new Error('there is no engine'); return found }
/** A call whose answer is waited for later. */
const begun = <T>(answer: Promise<T>): Promise<T> => { answer.catch(() => undefined); return answer }
/** Long enough for a call to reach the engine. */
const ARRIVED = 1500

await part('The engine hangs', async () => {
  const { engine } = now(), page = notice('오늘 배는 없습니다')
  process.kill(engine.pid, 'SIGSTOP')
  try {
    await keeps('hangs-draw', HARU, 'design_draw', page, NOTICE)
    await call('hangs-draft', HARU, 'design_read', { of: at(1, NOTICE) })
    // What another Keeper waits for in the meantime stands in the table of the calls.
    const again = begun(stays('hangs-draw-again', HARU, 'design_draw', page))
    await pause(ARRIVED)
    await call('hangs-another-keeper', MINARI, 'design_read', {})
    await again
    await refused('hangs-edit', HARU, 'design_edit', { draft: at(1, NOTICE), page: [{ old: '편지도', new: '편지와 소포도' }] })
  } finally { process.kill(engine.pid, 'SIGCONT') }
  await drawn('hangs', HARU, NOTICE, 1)
  await call('hangs-no-more', HARU, 'design_look', { of: [at(1, NOTICE)] })
})

await part('The engine ends', async () => {
  const idle = now().engine
  process.kill(idle.pid, 'SIGKILL')
  check('the engine that was killed is gone', !(await staying([idle], 10)).length)
  check('a new engine answers after the one that ended', (await call('killed-idle', HARU, 'design_look', { of: [at(right)], at: 'e5' })).pictures.length === 1)

  const { engine: busy } = now()
  process.kill(busy.pid, 'SIGSTOP')
  const once = begun(call('killed-at-work', HARU, 'design_look', { of: [at(right)], at: 'e6' }))
  await pause(ARRIVED)
  process.kill(busy.pid, 'SIGKILL')
  check('a question is asked again when the engine ended at work', (await once).pictures.length === 1)

  const { engine: another, browser } = now()
  if (!browser) throw new Error('the engine has no browser')
  process.kill(another.pid, 'SIGSTOP')
  const drawing = begun(call('browser-killed-at-work', HARU, 'design_look', { of: [at(right)], at: 'e13' }))
  await pause(ARRIVED)
  process.kill(browser.pid, 'SIGKILL')
  process.kill(another.pid, 'SIGCONT')
  check('a question is asked again when the browser ended at work', (await drawing).pictures.length === 1)

  // What comes of this one depends on where the second engine is by then. It is only written down.
  const { engine: first } = now()
  process.kill(first.pid, 'SIGSTOP')
  const twice = begun(call('killed-twice', HARU, 'design_look', { of: [at(1, LONG)], scale: 2 }))
  await pause(ARRIVED)
  process.kill(first.pid, 'SIGKILL')
  const second = await until(() => { const found = running(worker); return found?.browser && found.engine.pid !== first.pid ? found.engine : undefined }, 60)
  await pause(1000)
  if (second && !(await staying([second], 0)).length) console.log('  the second engine had ended by itself')
  else if (second) process.kill(second.pid, 'SIGKILL')
  await twice
  await call('killed-twice-look-again', HARU, 'design_look', { of: [at(1, LONG)], scale: 2 })
})

await part('masc ends in the middle of a draw', async () => {
  const page = notice('내일 첫 배는 10시입니다'), before = await newest(NOTICE), { engine } = now(), all = under(worker.pid!)
  process.kill(engine.pid, 'SIGSTOP')
  const lost = call('worker-killed', HARU, 'design_draw', page).then(() => 'it was answered', (problem: Error) => problem.message)
  await pause(2 * ARRIVED)
  process.kill(worker.pid!, 'SIGKILL')
  console.log(`  ${await lost}`)
  process.kill(engine.pid, 'SIGCONT')
  const still = await staying(all, 20)
  check('an engine ends by itself when its worker was killed', !still.length, still.map(p => p.command.slice(0, 160)).join('\n'))
  await begin()
  const { refused: no } = await call('worker-killed-same-call', HARU, 'design_draw', page)
  check('the call that was broken off makes one draft in all', !no && await newest(NOTICE) === before + 1, `${before} before, ${await newest(NOTICE)} after`)
  await drawn('worker-killed', HARU, NOTICE, before + 1)
})

// -- The next day. --

/** What reads and looks the same however often masc was started in between. Looks come first, since they draw again what is gone. */
const LASTING: readonly { readonly name: string; readonly tool: string; readonly args: object }[] = [
  { name: 'look', tool: 'design_look', args: { of: [at(right)] } },
  { name: 'look-two', tool: 'design_look', args: { of: [at(1), at(night)] } },
  { name: 'look-element', tool: 'design_look', args: { of: [at(right)], at: 'e4' } },
  { name: 'designs', tool: 'design_read', args: {} },
  { name: 'design', tool: 'design_read', args: { of: ISLAND } },
  { name: 'draft', tool: 'design_read', args: { of: at(right) } },
  { name: 'element', tool: 'design_read', args: { of: `${at(right)}#e4` } },
  ...['page', 'foundation', 'parts', 'report', 'outline'].map(what => ({ name: what, tool: 'design_read', args: { of: at(right), what } })),
  ...['brief', ...SAID].map(what => ({ name: what, tool: 'design_read', args: { of: ISLAND, what } })),
  ...(offers('design_release') ? [{ name: 'release', tool: 'design_read', args: { of: FIRST } }, { name: 'release-file', tool: 'design_read', args: { of: FIRST, file: 'DESIGN.md' } }] : []),
]
async function lasting(when: string): Promise<Map<string, Told>> {
  const all = new Map<string, Told>()
  for (const { name, tool, args } of LASTING) all.set(name, await call(`${when}-${name}`, HARU, tool, args))
  return all
}
function compare(when: string, before: ReadonlyMap<string, Told>, after: ReadonlyMap<string, Told>): void {
  for (const [name, { text, pictures }] of before) {
    const now = after.get(name)!
    check(`${when}: ${name} reads the same`, now.text === text)
    const same = pictures.length === now.pictures.length && pictures.every((picture, i) => picture.equals(now.pictures[i]!))
    if (!same) console.log(`  ${when}: the picture of ${name} has other bytes`)
  }
}

await part('masc is started again', async () => {
  const before = await lasting('before')
  await end()
  await begin()
  const after = await lasting('after')
  compare('after a restart', before, after)
  check('after a restart: the kept drawing is the same picture', !!before.get('look')!.pictures[0]?.equals(after.get('look')!.pictures[0]!))
  await stays('after-first-draw', HARU, 'design_draw', DRAW)
  await stays('after-mend', HARU, 'design_edit', MEND)
  await keeps('after-another-edit', HARU, 'design_edit', { draft: at(night), page: [{ old: '다음 편지 배', new: '다음 배' }], see: ['390'] }, ISLAND)

  // The rows of the drawings stay, and their files are gone. A draft says so until somebody looks at it, and then all is as it was.
  const whole = await lasting('whole')
  await end()
  rmSync(join(room, 'state/drawn'), { recursive: true })
  await begin()
  const { text: gone } = await call('thrown-away-design', HARU, 'design_read', { of: ISLAND })
  const drafts = [...gone.matchAll(new RegExp(`^ {2}${ISLAND}/(\\d+), by .*$`, 'gm'))]
  check('a draft whose drawing was thrown away says so', drafts.length > 0 && drafts.every(([line]) => line.endsWith(': not drawn yet')), gone)
  for (const [, n] of drafts) await call(`look-again-${n}`, HARU, 'design_look', { of: [at(Number(n))] })
  compare('after the drawings were thrown away', whole, await lasting('drawn-again'))
})

if (board) await part('Only the board is open, and no drawing is there', async () => {
  const LONGEST = 180_000, BETWEEN = 250, from = Date.now()
  const drafts = async () => (await designCalled(ISLAND))?.drafts ?? []
  const states = (some: readonly Draft[]) => some.map(({ n, state, why }) => `${n} ${state}${why ? ` (${why})` : ''}`).join(', ')
  const before = new Map((await drafts()).map(({ n, shots }) => [n, JSON.stringify(shots)]))
  await end()
  rmSync(join(room, 'state/drawn'), { recursive: true })
  await begin()
  const opened = await drafts()
  check('what has no picture is being drawn as soon as somebody opens the design', opened.length > 0 && opened.every(({ state }) => state === 'drawing'), states(opened))

  /** Their numbers, as they came. */
  const order: number[] = []
  const watched = async (enough: (now: readonly Draft[]) => boolean): Promise<readonly Draft[]> => {
    for (;;) {
      const now = await drafts()
      order.push(...now.filter(({ n, state }) => state !== 'drawing' && !order.includes(n)).map(({ n }) => n))
      if (enough(now) || Date.now() - from > LONGEST) return now
      await pause(BETWEEN)
    }
  }
  await watched(() => order.length >= 2)
  const there = order.length
  const made = await keeps('draws-meanwhile', HARU, 'design_edit', { draft: at(night), page: [{ old: '다음 편지 배', new: '오늘 남은 배' }], see: ['390'] }, ISLAND)
  await watched(() => true)
  // The one that is being made can be there just before the call is, and then the next one is begun.
  check('a Keeper who draws meanwhile does not wait for all of them', order.includes(made) && order.length <= there + 3, order.join(', '))
  const all = await watched(now => now.every(({ state }) => state !== 'drawing')), alone = order.filter(n => n !== made)
  check('nobody looks again, and all of them are drawn', all.every(({ state }) => state === 'drawn'), states(all))
  check('they come one after the other, the newest first', alone.every((n, i) => i === 0 || n < alone[i - 1]!), order.join(', '))
  for (const { n, shots } of all) if (n !== made && before.get(n) !== JSON.stringify(shots)) console.log(`  ${at(n)} has other pictures than before`)

  const lasts = async () => (await operate<{ readonly designs: readonly { readonly design: string; readonly last: Draft }[] }>({ kind: 'board' })).result.designs
  let cards = await lasts()
  check('the first page has the last draft of each design drawn, too', cards.some(({ last }) => last.state === 'drawing'))
  while (cards.some(({ last }) => last.state === 'drawing') && Date.now() - from < LONGEST) { await pause(BETWEEN); cards = await lasts() }
  check('and it says why of those that cannot be drawn', cards.every(({ last }) => last.state === 'drawn' || (last.state === 'not_drawn' && !!last.why)), cards.map(({ design, last }) => `${design}/${states([last])}`).join(', '))
  note('drawn-by-itself', 'lane_operator', { order, seconds: (Date.now() - from) / 1000, cards: cards.map(({ design, last }) => `${design}/${states([last])}`) })
})

await part('No browser is here', async () => {
  await end()
  const state = join(room, 'no-browser')
  await begin({ state, options: ['--folder', shared, '--browser', '/nowhere/chromium'] })
  await keeps('no-browser-draw', HARU, 'design_draw', DRAW, ISLAND)
  await call('no-browser-look', HARU, 'design_look', { of: [at(1)] })
  await keeps('no-browser-edit', HARU, 'design_edit', { draft: at(1), page: [{ old: '한 시간 쉽니다', new: '한 시간 쉬어요' }] }, ISLAND)
  await call('no-browser-draft', HARU, 'design_read', { of: at(1) })
  if (asks) await refused('no-browser-show', HARU, 'design_show', { design: ISLAND, drafts: [1], question: '이대로 붙여도 될까요?', decides: 'look' })
  if (offers('design_release')) await refused('no-browser-release', HARU, 'design_release', { draft: at(1) })
  if (board) note('no-browser-design', 'lane_operator', await designCalled(ISLAND))
  await end()
  await begin({ state })
  check('what no browser drew is drawn when one is there', (await call('browser-came-look', HARU, 'design_look', { of: [at(1)] })).pictures.length === 1)
  await stays('browser-came-draw-again', HARU, 'design_draw', DRAW)
})

await part('The package has no engine, and then there is no node', async () => {
  await end()
  const bare = join(room, 'bare'), nothing = join(room, 'nothing')
  cpSync(carried, bare, { recursive: true })
  rmSync(join(bare, 'engine'), { recursive: true })
  mkdirSync(nothing)
  for (const [name, how] of Object.entries({ 'no-engine': { folder: bare }, 'no-node': { env: { PATH: nothing } } })) {
    await begin({ state: join(room, name), ...how })
    await call(`${name}-how-to-draw`, HARU, 'design_read', {})
    await refused(`${name}-draw-with-a-foundation`, HARU, 'design_draw', DRAW)
    await keeps(`${name}-draw`, HARU, 'design_draw', notice('오늘 배는 없습니다'), NOTICE)
    await call(`${name}-look`, HARU, 'design_look', { of: [at(1, NOTICE)] })
    if (offers('design_release')) await refused(`${name}-release`, HARU, 'design_release', { draft: at(1, NOTICE) })
    await end()
  }
})

// Something that hangs would keep this program from ending.
process.exit(summed() ? 1 : 0)
