// Projects on the design board: the designs of four Keepers lie on one table, and a person puts together what belongs together.
import assert from 'node:assert/strict'
import { designBoardPath, designStoryLink } from '../src/routes/paths.ts'
import { aDraft, aRound, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { fullyVisible, showPage } from './theme-inspection.mjs'

const OVEN = { ground: '#fbf3e4', ink: '#3b2a1d', accent: '#b4551f', paper: '#fffdf8', line: '#e6d6bd' }
const LANTERN = { ground: '#141b33', ink: '#f3f0ff', accent: '#ffb347', paper: '#202a4d', line: '#3b4677' }
const CHALK = { ground: '#24463a', ink: '#f4f1e6', accent: '#f2c14e', paper: '#2d5547', line: '#4c7a68' }
const TIDE = { ground: '#e7f1f5', ink: '#12303d', accent: '#0f7c8a', paper: '#ffffff', line: '#b9d3dc' }

const row = (name, when) => `<article data-part="bread-row"><i></i><p><b>${name}</b><br>${when}</p></article>`
const order = (name, price) => `<section data-part="order-card"><h2>${name}</h2><p>${price}</p><button>담기</button></section>`
const line = (name, more) => `<article><p><b>${name}</b><br>${more}</p></article>`
const specimen = look => [
  `<section>${Object.entries(look).map(([name, colour]) => `<p><i style="background:${colour}"></i> ${name} ${colour}</p>`).join('')}</section>`,
  ...[48, 34, 24, 17, 13].map(size => `<p style="font-size:${size}px">가나다 Aa 123<br>${size}px</p>`),
  ...[8, 16, 24, 48].map(gap => `<p style="padding-left:${gap}px; background:var(--line)">간격 ${gap}px</p>`),
]
const PAGES = {
  'slow-bread': [OVEN, '느린 빵집', '천천히 부풀린 빵을 여덟 시부터 굽습니다.',
    [row('통밀 식빵', '오전 8시'), row('감자 치아바타', '오전 10시'), order('오늘의 상자', '빵 네 가지, 12,000원')]],
  'bread-day': [OVEN, '오늘 굽는 빵', '갓 나온 시간에 맞춰 오세요.',
    [['통밀 식빵', '오전 8시'], ['감자 치아바타', '오전 10시'], ['무화과 깜빠뉴', '오전 11시'], ['소금빵', '오후 1시'], ['단팥빵', '오후 3시'],
      ['호밀빵', '오후 5시']].map(bread => row(...bread))],
  'bread-now': [OVEN, '지금 나온 빵', '따뜻할 때 드세요.', [row('소금빵', '오후 1시'), row('단팥빵', '오후 3시')]],
  'order-desk': [OVEN, '주문 받기', '오늘 찾아갈 빵을 고르세요.',
    [order('통밀 식빵', '6,500원'), order('감자 치아바타', '4,800원'), order('무화과 깜빠뉴', '8,000원')]],
  'shop-sign': [CHALK, '굽는 중', '문은 열려 있습니다.', []],
  'night-stall': [LANTERN, '야시장', '금요일과 토요일, 해가 진 뒤에 엽니다.', [line('꼬치', '첫째 골목'), line('군밤', '둘째 골목'), line('찻집', '우물 옆')]],
  'lantern-map': [LANTERN, '골목 약도', '등불을 따라오세요.', [line('들어오는 길', '시장 정문에서 왼쪽'), line('나가는 길', '우물 지나 오른쪽')]],
  'tide-table': [TIDE, '물때표', '갯벌에 들어가기 전에 보세요.', [line('만조', '오전 6시 12분'), line('간조', '오후 12시 31분'), line('만조', '오후 6시 50분')]],
  oven: [OVEN, 'oven', '갓 구운 빵의 색과 둥근 모서리', specimen(OVEN)],
  lantern: [LANTERN, 'lantern', '밤 골목의 등불', specimen(LANTERN)],
}

const sheet = ([look, title, about, rows]) => `<!doctype html><html lang="ko"><meta charset="utf-8"><style>
  :root { ${Object.entries(look).map(([name, colour]) => `--${name}:${colour}`).join(';')} }
  * { box-sizing:border-box; margin:0; padding:0 }
  body { min-height:100vh; padding:36px 24px 48px; color:var(--ink); background:var(--ground); font:17px/1.5 sans-serif }
  h1 { font-size:38px; line-height:1.25 } h1 + p { margin-top:6px }
  main { display:grid; gap:16px; margin-top:28px }
  article, section { padding:16px 18px; border:1px solid var(--line); border-radius:18px; background:var(--paper) }
  [data-part=bread-row] { display:flex; gap:16px; align-items:center }
  i { display:inline-block; flex:none; width:48px; height:48px; border-radius:50%; background:var(--accent); vertical-align:middle }
  button { margin-top:12px; padding:10px 18px; border:0; border-radius:99px; color:white; background:var(--accent); font:inherit }
  @media (width >= 900px) { body { padding:72px 96px } h1 { font-size:72px } main { grid-template-columns:repeat(3, 1fr) } }
</style><h1>${title}</h1><p>${about}</p><main>${rows.join('')}</main></html>`

/** Each page in two sizes, and where its parts lie. Both readers look at the same pictures. */
export async function drawProjectSheets(browser) {
  const files = new Map(), boxes = new Map()
  const shots = Object.fromEntries(Object.keys(PAGES).map(name => [name, []]))
  for (const viewport of [{ width: 390, height: 844 }, { width: 1440, height: 900 }]) {
    const tab = await browser.newPage({ viewport })
    try {
      for (const [name, page] of Object.entries(PAGES)) {
        await showPage(tab, sheet(page))
        const parts = await tab.evaluate(async () => {
          await document.fonts.ready
          return [...document.querySelectorAll('[data-part]')].map(element => {
            const { x, y, width, height } = element.getBoundingClientRect()
            return { tag: element.localName, part: element.dataset.part, x, y, width, height }
          })
        })
        const bytes = await tab.screenshot({ type: 'png', scale: 'css', fullPage: true })
        const [width, height] = [bytes.readUInt32BE(16), bytes.readUInt32BE(20)]
        const picture = await sha256(bytes)
        files.set(picture, { type: 'image/png', bytes })
        boxes.set(picture, [
          { mark: 'e1', tag: 'body', label: '', x: 0, y: 0, width, height },
          ...parts.map((part, place) => ({ mark: `e${place + 2}`, label: '', around: 0, ...part })),
        ])
        shots[name].push({ width, height, picture, glance: picture, frame: String(viewport.width) })
      }
    } finally {
      await tab.close()
    }
  }
  console.info('Design project sheets:', files.size)
  return { files, boxes, shots }
}

export async function checkDesignProjects({ page, origin, size, capture, sheets: { files, boxes, shots } }) {
  // Nothing in the second name lets a line break.
  const installation = 'studio', bakery = '동네 빵집', market = 'riverside_night_market_with_lanterns'
  const made = (design, owner, brief, more) => ({
    design, owner, brief, frames: ['390', '1440'], drafts: [aDraft(1, shots[design], { who: owner })], rounds: [], ...more,
  })
  const designs = [
    made('bread-day', 'dawn', '하루에 굽는 빵과 시간', {
      wears: 'slow-bread',
      drafts: [aDraft(2, shots['bread-now'], { from: 1, who: 'dawn' }), aDraft(1, shots['bread-day'], { who: 'dawn' })],
      rounds: [aRound('bread-day', 1, { 1: shots['bread-day'], 2: shots['bread-now'] }, [1, 2], {
        question: '빵이 나오는 시간을 어느 쪽에서 먼저 찾으셨나요?', who: 'dawn',
      })],
    }),
    made('night-stall', 'mist', '야시장 안내', { project: market }),
    made('order-desk', 'dawn', '주문 받는 화면', { wears: 'slow-bread' }),
    made('shop-sign', 'noon', '가게 문에 거는 판'),
    made('lantern-map', 'mist', '시장까지 오는 길', { project: market, wears: 'night-stall' }),
    made('slow-bread', 'dawn', '가게를 처음 보는 사람에게'),
    made('tide-table', 'tide', '오늘 물때'),
  ]
  const shared = inside => {
    const of = (...names) => names.filter(name => inside.includes(name))
    const foundation = (name, designs) => ({ name, about: PAGES[name][2], designs, state: 'drawn', shots: shots[name].slice(0, 1) })
    const held = rows => rows.filter(({ designs }) => designs.length > 0)
    return {
      foundations: held([foundation('oven', of('bread-day', 'order-desk', 'slow-bread')), foundation('lantern', of('night-stall', 'lantern-map'))]),
      parts: held([
        { name: 'bread-row', designs: of('bread-day', 'slow-bread'), alike: true },
        { name: 'order-card', designs: of('order-desk', 'slow-bread'), alike: false },
      ]),
    }
  }
  const studio = designStudio({ installation, files, designs, boxes, shared })
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    switch (graphqlOperation(request.url(), { body: request.postData() })) {
      case 'LaneAddonsRelayQuery': return route.fulfill({ json: studio.addons() })
      case 'PulseGoalsQuery': return route.fulfill({ json: { data: { goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] } } } })
      default: return route.fallback()
    }
  })
  await page.route(url => url.origin === origin && url.pathname.startsWith('/api/v1/lane-addons/'), async route => {
    const request = route.request()
    const answer = await studio.fetch(request.url(), { body: request.postData() })
    if (answer === undefined) return route.fallback()
    return route.fulfill({ status: answer.status, json: await answer.json() })
  })

  const board = page.locator('.db-room'), table = board.locator('.db-table')
  const named = (role, name) => board.getByRole(role, { name, exact: true })
  const press = target => size === 'phone' ? target.tap() : target.click()
  const scrollTo = target => target.evaluate(element => element.scrollIntoView({ block: 'start', behavior: 'instant' }))
  const inProject = name => designs.filter(({ project }) => project === name).map(({ design }) => design).sort()
  /** What is near the window has its picture, and nothing lies beyond the side of the table. */
  const keep = async step => {
    await page.waitForFunction(() => {
      const room = document.querySelector('.db-table').getBoundingClientRect()
      const isSeen = element => {
        const { top, bottom } = element.getBoundingClientRect()
        return bottom > room.top && top < room.bottom
      }
      const pictures = [...document.querySelectorAll('.db-table img')]
      return pictures.length > 0 && pictures.every(image => image.complete)
        && ![...document.querySelectorAll('.db-table [data-sha]')].some(isSeen)
    })
    assert.equal(await table.evaluate(node => node.scrollWidth - node.clientWidth), 0, `${step}: nothing may lie beyond the side`)
    await capture(page, `${size}-design-projects-${step}`)
  }

  await page.goto(origin + '/dashboard/#' + designBoardPath(installation))
  await named('heading', '볼 것').waitFor()
  await keep('table')
  await scrollTo(named('heading', '프로젝트'))
  await keep('table-below')

  // What goes on from one foundation is picked already, so a name is all that is missing.
  await press(named('link', '프로젝트로 묶기'))
  const group = named('group', '프로젝트에 넣을 디자인')
  await group.waitFor()
  const picked = () => group.locator('label:has(:checked) > strong').allTextContents()
  assert.deepEqual((await picked()).sort(), ['bread-day', 'order-desk', 'slow-bread'])
  const gather = board.locator('.db-gather button')
  await board.getByRole('textbox').fill(bakery)
  await keep('gather')
  await table.evaluate(node => node.scrollTo({ top: node.scrollHeight, behavior: 'instant' }))
  assert(await gather.evaluate(fullyVisible), 'At the end of the designs the button must still be in the window')
  // On a phone they are longer than the window, so the row has stopped at the top by now.
  if (size === 'phone') {
    const above = await board.locator('.db-gather').evaluate(row =>
      Math.round(row.getBoundingClientRect().top - row.closest('.db-table').getBoundingClientRect().top))
    assert.equal(above, 0, 'No design may show through above the row that stays')
  }
  await keep('gather-end')
  await press(gather)
  await named('heading', bakery).waitFor()
  assert.deepEqual(inProject(bakery), ['bread-day', 'order-desk', 'slow-bread'])

  // A part is cut out of a picture, and that comes once it is near the window.
  const cut = board.locator('.db-cutting img').first()
  const parts = board.getByRole('heading', { name: /^부품/ })
  if (size === 'phone') {
    await keep('project')
    await press(board.getByRole('navigation').getByRole('button', { name: /^부품/ }))
    assert(await parts.evaluate(fullyVisible), 'The button must bring the parts into the window')
    await cut.waitFor()
  } else {
    await cut.waitFor()
    await keep('project')
    await scrollTo(parts)
  }
  await keep('parts')
  const specimen = named('button', '견본 모두 보기')
  await scrollTo(board.getByRole('heading', { name: /^바탕/ }))
  await press(specimen)
  await named('button', '접기').waitFor()
  await keep('specimen')

  // The part lies open in the page where it is, and the way back leads to the project.
  const part = board.getByRole('link', { name: 'order-card' })
  await press(part)
  await board.locator('img.db-page[src]').first().evaluate(image => image.decode())
  await capture(page, `${size}-design-projects-part`)
  await page.goBack()
  await named('heading', bakery).waitFor()

  // It is changed in one go: another name, and a design less.
  await press(named('link', '이름·디자인 바꾸기'))
  await group.waitFor()
  await press(group.locator('label', { hasText: 'order-desk' }))
  await board.getByRole('textbox').fill('느린 빵집')
  await keep('change')
  await press(named('button', '저장'))
  await named('heading', '느린 빵집').waitFor()
  assert.deepEqual([inProject('느린 빵집'), inProject(bakery)], [['bread-day', 'slow-bread'], []])
  await keep('changed')
  await press(named('button', '새 디자인 요청'))
  await board.getByRole('textbox').waitFor()
  await keep('ask')
  // All designs are of one Keeper. Another one comes in with the request, and somebody hears that before it goes.
  await board.getByRole('combobox', { name: '받는 Keeper' }).selectOption('mist')
  const comesIn = board.getByRole('status').filter({ hasText: 'mist' })
  await comesIn.evaluate(element => element.scrollIntoView({ block: 'center', behavior: 'instant' }))
  assert(await comesIn.evaluate(fullyVisible), 'Whoever asks must be able to read who comes in')
  await keep('ask-guest')

  await press(board.locator('.db-designs').getByRole('link', { name: /^slow-bread/ }))
  await named('heading', '시안 1').waitFor()
  await keep('design')
  await press(board.getByRole('link', { name: '느린 빵집', exact: true }))
  await named('heading', '느린 빵집').waitFor()
  await press(named('link', '볼 것으로 돌아가기'))
  await named('heading', '볼 것').waitFor()
  await scrollTo(named('heading', '프로젝트'))
  await keep('folders')
  await board.getByRole('searchbox').fill('빵집')
  await board.locator('.db-designs').waitFor()
  await keep('search')

  // In a light theme the room has colours of its own.
  await page.evaluate(() => { document.documentElement.dataset.theme = 'light' })
  await board.getByRole('searchbox').fill('')
  await scrollTo(named('heading', '프로젝트'))
  await keep('folders-light')
  await press(board.locator('.db-folders').getByRole('link', { name: /^느린 빵집/ }))
  await named('heading', '느린 빵집').waitFor()
  await keep('project-light')
  await press(named('link', '이름·디자인 바꾸기'))
  await group.waitFor()
  await keep('change-light')
  await page.goto(origin + '/dashboard/#' + designStoryLink(installation, 'night-stall'))
  await named('heading', '시안 1').waitFor()
  await keep('design-light')
  console.info(size, 'design projects passed')
}
