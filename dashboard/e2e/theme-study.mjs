// All requests in this round stay in the gallery's isolated browser context.
// Observation events travel through the same stream as the dashboard.
import { askAgain, checkGuidePrompt } from './theme-study-guide.mjs'
import { checkStudyLayout } from './theme-study-layout.mjs'
import { checkLandscape, checkStudyPlaces } from './theme-study-places.mjs'
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'
import { checkButton, checkRestoredPicture, resizeDashboard, setContrast, tabKey, waitForColours } from './theme-inspection.mjs'
import { useGalleryPalette } from './theme-palette-check.mjs'
import { withStudyAccount } from './theme-study-setup.mjs'

const address = {
  instance_id: 'practice-1', questions_lane: 'quiz/questions', topics_lane: 'quiz/topics',
  measures_lane: 'quiz/measures', sessions_lane: 'quiz/sessions', review_lane: 'quiz/review',
  scorecard_lane: 'quiz/scorecard',
}
const smallPhone = { width: 320, height: 568 }
const askId = 'morning-ask'
const installation = 'morning-study'
const gradeRequest = 'written-judgment'
const appealRequest = 'recheck'
const instance = {
  instance_id: address.instance_id, incarnation: address.instance_id, phase: { kind: 'attached' },
  runtime_presence: 'live', configuration: { id: installation, revision: 'demo' }, stopping: false,
  package: { resources: { max_reply_bytes: 65536 }, exact_outputs: { grade: {} } },
}
const held = { ...instance, host_requests: { waiting_complete: true, waiting: [{
  request_id: gradeRequest, reason: { reason: 'provider_unavailable', detail: 'private provider response' },
  model: { job: installation + '/grade', http_429_observed: true },
}] } }
const choice = (choice_id, label) => ({ choice_id, label, description: null })
const reading = {
  question_id: 'citation', header: 'Wiki의 변경 이력', mode: 'single', free_text: { allowed: true },
  prompt: '문제를 낸 뒤 Wiki를 수정했어요. 지난 풀이에는 어떤 근거가 남을까요?',
  choices: [
    choice('current', '지금 Wiki에 있는 최신 문장'),
    choice('pinned', '문제를 낼 때 인용한 문장'),
    choice('both', '수정 전후의 두 문장을 비교한 결과'),
  ],
}
const writing = {
  question_id: 'review', header: '오답 복습', mode: 'single',
  prompt: '오답을 다시 받을 때는 왜 처음 읽을 기간을 정하지 않을까요?',
  free_text: { allowed: true }, choices: [],
}
const words = '지난 문제의 근거를 다시 쓰므로 새 자료를 읽지 않아요.'
const wikiQuote = '퀴즈가 인용한 글은 출제 당시의 근거로 보관한다.'
const memoryQuote = '문서가 바뀐 뒤에도 판단한 시점의 근거를 남긴다.'
const taskQuote = 'Wiki 수정 뒤에도 출제할 때 인용한 문장이 남는지 확인했다.'
const readingNote = { topic: '인용', summary: '지난 판단을 검토하려면 그때 읽은 문장이 필요합니다.\n\nWiki가 바뀌어도 원래 인용은 남습니다.' }
const writingNote = { topic: '복습', summary: '복습은 이전에 놓친 문항과 근거를 다시 사용합니다.' }
const reviewQuote = '오답을 다시 낼 때는 새 자료를 읽거나 읽은 위치를 바꾸지 않는다.'
const target = { declaration_id: installation, ask_id: askId }
const answers = [
  { question_id: reading.question_id, response: { kind: 'chose', choice_ids: ['current'] } },
  { question_id: writing.question_id, response: { kind: 'wrote', text: words } },
]

function feedback(stage, at) {
  const graded = stage !== 'submitted'
  const disputed = stage === 'disputed'
  const session_id = 'morning'
  const row = (lane, fields) => ({
    lane_id: address.instance_id + '/' + lane, title: '아침 퀴즈', observed_at: at, fields,
  })
  const attempt = (question, { response }) => ({
    session_id, ask_id: askId, question_id: question.question_id, item_id: question.question_id,
    topic: question.header, question, response, judgments: [], grading: null,
  })
  const miss = {
    ...attempt(reading, answers[0]), verdict: 'incorrect', key: { kind: 'choices', choice_ids: ['pinned'] },
    study_note: readingNote,
    explanation: '페이지 내용이 달라져도 그때의 판정을 확인할 수 있어요.',
    sources: [
      { kind: 'wiki_page', source_id: 'Wiki', pin: 'study-notes@3', quote: wikiQuote },
      { kind: 'world_fact', source_id: 'recent', pin: 'claim-notes@' + 'a'.repeat(64), quote: memoryQuote },
      { kind: 'task', source_id: 'work', pin: 'task-17@' + 'b'.repeat(64), quote: taskQuote },
    ],
  }
  const score = graded ? { n: 1, d: 2 } : { n: 0, d: 1 }
  return [
    row(address.sessions_lane, {
      session_id, opened_at: at, score, counts: { awaiting_judgment: graded ? 0 : 1, skipped: 0, void: 0 }, failure: null,
      repository_file_versions: 'last_read',
      questions_requested: 5, posed: 2, rejected_drafts: [{ index: 1, reason: 'fixture citation' }],
    }),
    row(address.questions_lane, miss),
    row(address.questions_lane, {
      ...attempt(writing, answers[1]), verdict: graded ? 'correct' : 'awaiting_judgment',
      study_note: writingNote,
      key: { kind: 'rubric', points: ['지난 근거를 사용하고 새 자료는 읽지 않는다.'] },
      grading: disputed ? { state: 'waiting', request_id: appealRequest }
        : graded ? null : { state: 'waiting', request_id: gradeRequest },
      judgments: graded ? [{ request_id: disputed ? gradeRequest : appealRequest, rationale: '어떤 자료를 다시 쓰는지 설명했어요.' }] : [],
      sources: [{ kind: 'artifact', source_id: 'Artifact', pin: 'review-plan@2', quote: reviewQuote }],
    }),
    row(address.review_lane, { ...miss, latest: miss.verdict }),
    row(address.measures_lane, { score, recovery: { n: 0, d: 0 }, participation: { n: score.d, d: 2 } }),
    row(address.topics_lane, { topic: reading.header, open_debt: 1, misses: 1, attempts: 1 }),
    row(address.topics_lane, { topic: writing.header, open_debt: 0, misses: 0, attempts: graded ? 1 : 0 }),
    ...[1, 7, 30, null].map(days => row(address.scorecard_lane, {
      days, anchor_local_date: new Date(at * 1000).toLocaleDateString('sv-SE', { timeZone: 'Asia/Seoul' }), score, skipped: 0,
    })),
  ]
}

// After the written answer is graded the worker offers a private archive.
// Split inside a Korean character so the UI has to decode the byte stream.
function gradedStudy(at) {
  const version = { revision: 'graded' }
  const prefix = address.instance_id + '/'
  const rows = feedback('settled', at).map(row => ({ ...row, lane_id: row.lane_id.slice(prefix.length) }))
  const measures = rows.find(row => row.lane_id === address.measures_lane)
  const summary = [{ ...measures, lane_id: prefix + measures.lane_id, fields: { ...measures.fields, study_pages: version } }]
  const common = [address.questions_lane, address.sessions_lane, address.measures_lane, address.review_lane]
  const encode = entries => {
    const data = Buffer.from(JSON.stringify(entries))
    const split = data.indexOf('아침') + 1
    assert(split > 0)
    return { data, split }
  }
  const round = encode(rows.filter(row => common.includes(row.lane_id)))
  const archive = encode(rows)
  const calls = []
  function reply(route) {
    const request = route.request()
    assert.equal(request.method(), 'POST')
    const body = request.postDataJSON()
    const { ask_id, offset } = body.arguments
    const { data, split } = ask_id === undefined ? archive : round
    const scope = ask_id === undefined ? {} : { ask_id: askId }
    assert.deepEqual(body, {
      instance_id: address.instance_id, expected_incarnation: address.instance_id, mode: 'invoke',
      arguments: { kind: 'study_page', ...version, ...scope, offset },
    })
    assert(offset === 0 || offset === split)
    calls.push([ask_id, offset])
    const bytes = data.subarray(offset, offset === 0 ? split : data.length)
    return route.fulfill({ json: {
      kind: 'study_page', ...version, ...scope, offset, bytes: data.length, data_base64: bytes.toString('base64'),
      'io.github.jeong-sik/masc.observation-effect': 'reads_only',
    } })
  }
  return { summary, calls, reply, round, archive }
}

// Firefox can report a tiny negative margin when the drawer is flush
// with the viewport. Compare the overhang in rendered device pixels.
function insideViewport({ before, after, scale }) {
  return Math.round(Math.max(0, -before, -after) * scale) === 0
}

async function fits(view) {
  const bounds = await view.evaluate(el => {
    const r = el.getBoundingClientRect()
    return {
      before: r.left, after: innerWidth - r.right, scale: devicePixelRatio,
      overflow: el.scrollWidth - el.clientWidth,
    }
  })
  assert(insideViewport(bounds) && bounds.overflow <= 0, JSON.stringify(bounds))
}

async function reachable(button) {
  // A Playwright click would first scroll a hidden button into the viewport.
  const bounds = await button.evaluate(el => {
    const r = el.getBoundingClientRect()
    return {
      before: r.top, after: innerHeight - r.bottom, scale: devicePixelRatio,
      hit: el.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)),
    }
  })
  assert(insideViewport(bounds) && bounds.hit,
    'The intended action must be reachable without scrolling the panel: ' + JSON.stringify(bounds))
}

async function checkSystemChange(page, step, picked) {
  const backgrounds = new Set()
  for (const colorScheme of ['dark', 'light']) {
    await page.emulateMedia({ colorScheme })
    await page.locator(`html[data-theme-preset="${colorScheme}"]`).waitFor()
    await checkButton(step)
    assert.equal(await picked.getAttribute('aria-pressed'), 'true', 'Changing the system theme lost the selected answer')
    backgrounds.add(await step.evaluate(el => getComputedStyle(el).backgroundColor))
  }
  assert.equal(backgrounds.size, 2, 'The current question follows the system theme without reopening')
}

export function checkStudy(context) {
  const size = context.mobile ? 'phone' : 'desktop'
  const invite = { ...studyInvitation(Date.now() / 1000), ask_id: 'next-round' }
  return withStudyAccount({ ...context, size, installation, address, invite }, () => answerAndReview({ ...context, size }))
}

export function studyInvitation(at) {
  return { ...target, title: '아침 퀴즈', asked_at: at, context: null, questions: [reading, writing], study: address }
}

async function answerAndReview({ page, mobile, size, choose, capture, notify }) {
  const at = Math.floor(Date.now() / 1000)
  const ask = { ...studyInvitation(at), study_notes: [
    { question_id: reading.question_id, ...readingNote, quotes: [wikiQuote, memoryQuote, taskQuote] },
    { question_id: writing.question_id, ...writingNote, quotes: [reviewQuote] },
  ] }
  let study = ask.study
  const announce = () => notify({ dataset: 'dashboard_observation', topic: 'installation_asks' })
  const posts = []
  const images = new Map()
  let upcoming = []
  let reads = 0
  let published = mobile
  let stage = 'submitted'
  const retryAt = at + 3600
  const timed = { ...instance, host_requests: { waiting_complete: true, waiting: [{
    request_id: appealRequest, reason: { reason: 'every_slot_held', until: retryAt },
    model: { job: installation + '/grade', http_429_observed: false },
  }] } }
  const paged = gradedStudy(at)
  const onPages = url => url.pathname === '/api/v1/lane-addons/operator'
  await page.route(onPages, paged.reply)
  const onAsk = url => url.pathname === '/api/v1/lane-addons/asks'
  const onAnswer = url => url.pathname === '/api/v1/lane-addons/ask-answer'
  const onResults = url => url.pathname === '/api/v1/lane-addons' && url.searchParams.get('instance_id') === address.instance_id
  await page.route(onAsk, route => route.fulfill({ json: { asks: posts.length ? upcoming : [{ ...ask, study }] } }))
  await page.route(onAnswer, route => {
    posts.push(route.request().postDataJSON())
    return route.fulfill({ json: { ...target, recorded: true, answer_count: answers.length, told: null } })
  })
  await page.route(onResults, route => {
    reads++
    const worker = stage === 'settled' ? instance : stage === 'disputed' ? timed : held
    const rows = !published ? [] : stage === 'settled' ? paged.summary : feedback(stage, at)
    return route.fulfill({ json: { instances: [worker], rows } })
  })
  try {
    await choose('cult')
    const filter = page.getByTestId('lanes-filter-input')
    await filter.fill('dawn')
    const location = page.url()
    const bar = page.locator('.study-bar').filter({ has: page.locator('button.btn-primary') })
    const start = bar.locator('button.btn-primary')
    const overlay = page.locator('.study-overlay[data-state="open"]')
    const panel = overlay.locator('.study-panel')
    const openRound = async () => {
      await start.click()
      // The dialog mounts transparent. Its controls can be in the DOM
      // before the opening frame and both opacity transitions finish.
      await waitForColours(overlay)
      await waitForColours(panel)
    }
    const press = name => panel.getByRole('button', { name, exact: typeof name === 'string' }).click()
    announce()
    await start.waitFor()
    await bar.locator('.study-guide[data-pose=invite][data-picture=cult]').waitFor()
    assert(await filter.evaluate(el => document.activeElement === el), 'An arriving question took focus')
    const viewport = page.viewportSize()
    if (mobile) await resizeDashboard(page, smallPhone)
    const intro = bar.getByRole('status')
    const preview = intro.locator('span')
    await fits(bar)
    await fits(intro)
    assert(await preview.isVisible(), 'Show the question count and first topic before opening the quiz')
    // Inline spans have no clientWidth. Check the rendered text against
    // its clipping parent, including the block layout on a narrow phone.
    assert(await preview.evaluate(el => {
      const line = el.parentElement.getBoundingClientRect()
      const range = document.createRange()
      range.selectNodeContents(el)
      const text = range.getBoundingClientRect()
      return text.width > 0 && text.left >= line.left && text.right <= line.right
    }), 'Show the entire topic inside the quiz invitation')
    if (mobile) await fits(preview)
    await reachable(start)
    const scope = bar.getByRole('button', { name: /시험 범위와 노트 보기/ })
    await reachable(scope)
    // Use the tab order an operator uses. Calling focus() directly can
    // preserve pointer modality and skips the focus-visible interaction.
    await scope.and(page.locator(':enabled')).waitFor()
    await bar.getByRole('button', { name: '나중에', exact: true }).press(tabKey(page, { back: true }))
    await waitForColours(scope)
    const outline = await scope.evaluate(el => {
      const style = getComputedStyle(el)
      const ring = Math.max(0, parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth))
      const button = el.getBoundingClientRect()
      const clip = el.parentElement.getBoundingClientRect()
      return {
        active: document.activeElement === el, visible: el.matches(':focus-visible') && style.outlineStyle !== 'none',
        ring, scale: devicePixelRatio,
        x: { before: button.left - clip.left - ring, after: clip.right - button.right - ring },
        y: { before: button.top - clip.top - ring, after: clip.bottom - button.bottom - ring },
      }
    })
    console.info(size, 'study scope focus', JSON.stringify(outline))
    await capture(page, size + '-study-invite')
    assert(outline.active && outline.visible && [outline.x, outline.y].every(axis =>
      insideViewport({ ...axis, scale: outline.scale })),
    'The study invitation must show the keyboard focus ring inside the row ' + JSON.stringify(outline))
    if (mobile) await resizeDashboard(page, viewport)
    await page.keyboard.press('Enter')
    const book = panel.getByRole('region', { name: '주제별 정리 노트' })
    await book.getByText(wikiQuote, { exact: true }).waitFor()
    await fits(book)
    await capture(page, size + '-study-open-book')
    await press('나중에 계속')
    await panel.waitFor({ state: 'detached' })
    // Fill the first answer on the default theme and resume it from every other preset.
    const presets = ['dark', ...THEME_PRESETS.filter(id => id !== 'dark')]
    for (const theme of [...presets, 'palette']) {
      const palette = theme === 'palette' ? await useGalleryPalette(page) : null
      if (!palette) await choose(theme)
      await openRound()
      const picked = panel.getByRole('button', { name: /지금 Wiki/ })
      if (theme === 'dark') {
        const alternative = '수정한 뒤의 문장일 것 같아요.'
        await press('보기 대신 직접 입력')
        const draft = panel.getByRole('textbox')
        assert(await draft.evaluate(el => document.activeElement === el))
        await draft.fill(alternative)
        // A second operator disables the installation while the answer is being written.
        study = { state: 'disabled' }
        announce()
        const settings = panel.getByRole('link', { name: '연결과 설정' })
        await settings.waitFor()
        assert.equal(await settings.getAttribute('href'), `#/lanes/addons/${installation}?view=settings`)
        assert(await draft.evaluate(el => document.activeElement === el), 'A worker change interrupted the draft')
        await press('나중에 계속')
        await panel.waitFor({ state: 'detached' })
        await start.and(page.locator(':focus')).waitFor()
        await openRound()
        await settings.click({ trial: true })
        assert.equal(await draft.inputValue(), alternative)
        await fits(panel)
        await capture(page, size + '-study-disabled')
        const continued = '다시 읽어 보니 문제를 낼 때의 문장 같아요.'
        await draft.fill(continued)
        study = address
        announce()
        await settings.waitFor({ state: 'detached' })
        // The link also disappears while a read is stale. Wait until the
        // shell can reopen this question from a fresh response.
        // The invitation is hidden while its question is already open.
        await bar.locator('button.btn-primary:enabled').waitFor({ state: 'attached' })
        assert.equal(await draft.inputValue(), continued)
        assert(await draft.evaluate(el => document.activeElement === el), 'Restarting a quiz interrupted the draft')
        // The whole option, including the margin around its label, takes the choice.
        await panel.locator('.wk-ask-choice-card').filter({ hasText: reading.choices[0].label }).click({ position: { x: 5, y: 10 } })
      }
      await panel.locator('.wk-chip[aria-pressed=true]').waitFor()
      assert.equal(await picked.getAttribute('aria-pressed'), 'true')
      await fits(panel)
      const step = panel.getByRole('radio', { checked: true })
      await checkButton(step)
      if (theme === 'system') {
        await checkSystemChange(page, step, picked)
      } else if (palette) {
        const colours = await step.evaluate(el => {
          const css = getComputedStyle(el)
          const context = document.createElement('canvas').getContext('2d')
          context.fillStyle = css.backgroundColor
          return [css.getPropertyValue('--brass-1').trim(), css.getPropertyValue('--cta-bg').trim(), context.fillStyle]
        })
        assert.deepEqual(colours, [palette.accent, palette.action, palette.action])
      } else {
        const root = page.locator('html')
        assert.equal(await root.getAttribute('data-theme-preset'), theme)
        assert.equal(await root.getAttribute('data-dashboard-look'), isPictureTheme(theme) ? theme : null)
      }
      await checkGuidePrompt({ panel, picture: palette?.base ?? theme, prompt: reading.prompt, pose: 'answer' })
      await checkLandscape(panel, palette?.base ?? theme, images)
      if (theme === 'cult') {
        await askAgain({ page, panel, picked, reading, capture, size })
        await checkStudyLayout({ page, mobile, panel, picked, filter, capture, press })
      }
      await capture(page, size + '-study-' + theme)
      if (palette) await picked.focus()
      else {
        await press('나중에 계속')
        await panel.waitFor({ state: 'detached' })
      }
    }
    const picture = await page.locator('html').getAttribute('data-dashboard-look')
    assert(picture, 'The custom palette has a picture')
    await setContrast(page, 'more')
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    if (mobile) await resizeDashboard(page, smallPhone)
    await fits(panel)
    await panel.locator('.study-guide').waitFor({ state: 'detached' })
    await checkLandscape(panel, null, images)
    const selected = panel.getByRole('button', { name: reading.choices[0].label, pressed: true })
    assert(await selected.evaluate(el => document.activeElement === el), 'Contrast changed the focused answer')
    await capture(page, size + '-study-contrast')
    const next = panel.getByRole('button', { name: /다음 문제/ })
    await reachable(next)
    await setContrast(page, 'no-preference')
    await checkRestoredPicture(next, picture)
    await next.click()
    const writingField = panel.getByRole('textbox')
    await writingField.fill(words)
    assert.equal(await page.locator('html').getAttribute('data-dashboard-look'), picture)
    await checkGuidePrompt({ panel, picture, prompt: writing.prompt, pose: 'answer' })
    assert(await writingField.evaluate(el => document.activeElement === el))
    await press('노트 열기')
    await book.getByText(ask.study_notes[1].summary).waitFor()
    assert(!(await book.getByText(wikiQuote).isVisible()), 'The current question opens its own chapter')
    await fits(book)
    await capture(page, size + '-study-writing-book')
    await press('노트 닫기')
    assert.equal(await writingField.inputValue(), words)
    await writingField.focus()
    assert.equal(reads, 0, 'Opening a question or editing an answer fetched its solution')
    assert.deepEqual(posts, [])
    assert.deepEqual(paged.calls, [])
    await reachable(panel.getByRole('button', { name: '제출하고 풀이 보기' }))
    await capture(page, size + '-study-writing')
    await press('제출하고 풀이 보기')
    if (!mobile) {
      // A grade can arrive after the operator returned to the workspace.
      await press('오답 복습 0')
      await filter.fill('dawn')
      published = true
      notify({ dataset: 'lane_addons', instance_id: address.instance_id })
      await panel.locator('.study-recall .study-options').waitFor()
      assert(await filter.evaluate(el => document.activeElement === el), 'A late practice card took focus')
      await press('이번 풀이')
    }
    await panel.locator('[data-verdict=awaiting_judgment]').waitFor()
    await panel.locator('.study-round .study-guide[data-pose=waiting]').waitFor()
    const issued = panel.getByRole('note', { name: '출제 내역' })
    await panel.getByText('이번 회차의 저장소 파일 · 마지막으로 읽은 버전만', { exact: true }).waitFor()
    await issued.waitFor()
    assert.deepEqual((await issued.innerText()).match(/\d+/g), ['5', '2', '1'])
    await capture(page, size + '-study-waiting')
    const wait = panel.getByRole('status', { name: '채점 대기 사유' })
    await wait.getByText(/HTTP 429/).waitFor()
    assert.equal(await wait.locator('time').count(), 0)
    assert.equal(await wait.getByRole('link').getAttribute('href'), '#/models?job=morning-study%2Fgrade')
    assert(!(await panel.innerText()).includes('private provider response'))
    await wait.evaluate(el => el.scrollIntoView({ block: 'center' }))
    await fits(wait)
    await capture(page, size + '-study-grade-wait')
    assert.deepEqual(posts, [{ ...target, answers }])
    // A challenge is already on record. The host still reports the previous
    // verdict while the new request has a scheduled hold of its own.
    stage = 'disputed'
    notify({ dataset: 'lane_addons', instance_id: address.instance_id })
    const recheck = panel.locator('details[data-verdict=correct]')
    await recheck.locator('time').waitFor()
    assert.equal(await recheck.locator('time').getAttribute('datetime'), new Date(retryAt * 1000).toISOString())
    assert(!(await recheck.innerText()).includes('HTTP 429'))
    await panel.locator('.study-round .study-guide[data-pose=waiting]').waitFor()
    const previousScore = await panel.locator('.study-round h3').innerText()
    await recheck.locator(':scope > summary').evaluate(el => el.scrollIntoView({ block: 'start' }))
    await fits(recheck)
    await capture(page, size + '-study-recheck')
    stage = 'settled'
    notify({ dataset: 'lane_addons', instance_id: address.instance_id })
    await panel.locator('[data-verdict=correct]').waitFor()
    await wait.waitFor({ state: 'detached' })
    await panel.locator('.study-round').evaluate(el => el.scrollIntoView({ block: 'start' }))
    await panel.locator('.study-round .study-guide[data-pose=review]').waitFor()
    assert.equal(await panel.locator('.study-round h3').innerText(), previousScore)
    assert.deepEqual((await issued.innerText()).match(/\d+/g), ['5', '2', '1'])
    await fits(panel)
    await capture(page, size + '-study-grade')
    const roundReads = [[askId, 0], [askId, paged.round.split]]
    assert.deepEqual(paged.calls, roundReads)
    await press('전체 기록')
    await issued.waitFor({ state: 'hidden' })
    const score = panel.getByRole('progressbar', { name: '정답 비율' }).first()
    assert.equal(await score.evaluate(el => el.value / el.max), 0.5)
    await capture(page, size + '-study-score')
    const search = panel.getByRole('searchbox', { name: '풀이 검색' })
    const miss = panel.locator('details[data-verdict=incorrect]')
    await miss.waitFor()
    await search.fill('그때 읽은 문장')
    await panel.locator('details[data-verdict=correct]').waitFor({ state: 'detached' })
    await miss.locator(':scope > summary').press('Enter')
    const matched = miss.locator('.study-original[open] p')
    await matched.waitFor()
    assert.equal(await matched.textContent(), ask.study_notes[0].summary)
    await matched.evaluate(el => el.scrollIntoView({ block: 'center' }))
    await fits(miss)
    await capture(page, size + '-study-review-note')
    await search.fill('review-plan@2')
    await miss.waitFor({ state: 'detached' })
    assert.equal(await panel.locator('details[data-verdict=correct]').count(), 1)
    await press('복습할 문제')
    const reset = panel.getByRole('button', { name: '조건 지우기' })
    await reset.press('Enter')
    await reset.waitFor({ state: 'detached' })
    assert(await search.evaluate(el => document.activeElement === el), 'The search lost focus when the reset disappeared')
    await page.keyboard.press('y')
    await page.keyboard.press('n')
    assert.equal(await search.inputValue(), 'yn')
    await search.fill('')
    await press('복습할 문제')
    await miss.waitFor()
    assert.equal(await panel.locator('details[data-verdict]').count(), 1)
    await search.evaluate(el => el.scrollIntoView({ block: 'center' }))
    const close = panel.getByRole('button', { name: '닫기', exact: true })
    const results = panel.getByRole('region', { name: '풀이와 복습' })
    await reachable(close)
    await fits(results)
    await fits(panel)
    await capture(page, size + '-study-history')
    await press('모두')
    await press(/Wiki의 변경 이력 .*복습/)
    await panel.locator('.study-options').waitFor()
    const practice = panel.locator('.study-recall')
    await practice.locator('.study-guide[data-pose=ask]').waitFor()
    await checkLandscape(panel, picture, images)
    await capture(page, size + '-study-recall')
    assert.equal(await panel.getByText(wikiQuote, { exact: true }).count(), 0)
    assert.equal(await practice.locator('blockquote').count(), 0)
    assert.equal(await practice.locator('.study-original').count(), 0)
    await press(reading.choices[1].label)
    await practice.locator('.study-guide[data-pose=answer]').waitFor()
    await press('답과 근거 보기')
    await practice.locator('.study-guide[data-pose=review]').waitFor()
    const reviewNote = practice.locator('.study-original')
    const toggleNote = reviewNote.locator('summary')
    assert.equal(await reviewNote.evaluate(el => el.open), false)
    await toggleNote.press('Enter')
    assert.equal(await reviewNote.locator('p').textContent(), ask.study_notes[0].summary)
    await fits(reviewNote)
    await toggleNote.press('Enter')
    await panel.getByText(wikiQuote, { exact: true }).waitFor()
    for (const [quote, link, pin] of [
      [memoryQuote, '#/knowledge/memory?claim=claim-notes', 'claim-notes@' + 'a'.repeat(64)],
      [taskQuote, '#/work/tasks/task-17', 'task-17@' + 'b'.repeat(64)],
    ]) {
      const citation = practice.locator('figure').filter({ hasText: quote })
      assert.equal(await citation.getByRole('link').getAttribute('href'), link)
      const disclosure = citation.locator('details')
      const toggle = disclosure.locator('summary')
      assert.equal(await disclosure.evaluate(el => el.open), false)
      await toggle.click()
      assert.equal(await disclosure.evaluate(el => el.open), true)
      assert.equal(await disclosure.locator('code').textContent(), pin)
      await fits(citation)
      await toggle.click()
    }
    await practice.getByText(memoryQuote, { exact: true }).evaluate(el => el.scrollIntoView({ block: 'center' }))
    await capture(page, size + '-study-context')
    await panel.getByRole('button', { name: '기억했습니다' }).scrollIntoViewIfNeeded()
    await reachable(close)
    await fits(results)
    await fits(panel)
    await capture(page, size + '-study-source')
    await press('기억했습니다')
    const progress = panel.getByRole('progressbar', { name: '이번 복습' })
    assert.equal(await progress.evaluate(el => el.value), 1)
    await practice.locator('.study-guide[data-pose=done]').waitFor()
    await capture(page, size + '-study-done')
    if (mobile) await press('닫기')
    else {
      await press('전체 기록')
      await search.fill('기록에 없는 주제')
      await reset.press('Enter')
      await reset.waitFor({ state: 'detached' })
      await page.keyboard.press('Escape')
    }
    await panel.waitFor({ state: 'detached' })
    assert.equal(page.url(), location)
    assert.equal(await filter.inputValue(), 'dawn')
    const readsBeforeMoving = reads
    assert.equal(new Set(images.values()).size, presets.filter(isPictureTheme).length)
    await checkStudyPlaces({
      page, mobile, capture, size, bar, panel, reading, images, openRound, press, base: picture,
      publish(ask_id, title) {
        upcoming = [{ ...ask, ask_id, title, study }]
        announce()
      },
    })
    assert.equal(reads, readsBeforeMoving, 'A local picture or a new draft must not fetch a solution')
    assert.deepEqual(posts, [{ ...target, answers }], 'Rehearsal must stay local')
    assert.deepEqual(paged.calls, [...roundReads, [undefined, 0], [undefined, paged.archive.split]])
    console.info(size, 'study', { reads, pages: paged.calls.length, submissions: posts.length, stage, reviewed: reading.question_id, presets: presets.length })
  } finally {
    await page.unroute(onAsk)
    await page.unroute(onAnswer)
    await page.unroute(onResults)
    await page.unroute(onPages)
  }
}
