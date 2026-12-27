// One mounted conversation per viewport. Measure the actual controls, message
// contrast and the row reached by the keyboard while the user has an unsent draft.
import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { PICTURE_THEMES } from '../src/lib/appearance-names.ts'
import { keeperPath, ROUTE } from '../src/routes/paths.ts'
import { waitForColours } from './theme-inspection.mjs'

async function readChat(chat) {
  await waitForColours(chat)
  return chat.evaluate(root => {
    const item = selector => {
      const node = root.querySelector(selector)
      if (!node) throw new Error('Missing conversation element ' + selector)
      return node
    }
    const input = item('.kp-composer textarea.kp-textarea')
    const field = item('.kp-chat-picture')
    const stage = item('.kp-chat-stage')
    const answer = item('.kp-msg[data-role=assistant]')
    const body = answer.querySelector('.kp-msg-body')
    const ctx = document.createElement('canvas').getContext('2d')
    function light(colour) {
      ctx.fillStyle = colour
      ctx.fillRect(0, 0, 1, 1)
      const linear = value => {
        const n = value / 255
        return n <= 0.04045 ? n / 12.92 : ((n + 0.055) / 1.055) ** 2.4
      }
      const [r,g,b] = ctx.getImageData(0, 0, 1, 1).data
      return linear(r) * 0.2126 + linear(g) * 0.7152 + linear(b) * 0.0722
    }
    const background = light(getComputedStyle(answer).backgroundColor)
    const text = light(getComputedStyle(body).color)
    const controls = [...root.querySelectorAll('.kp-chat-toolbar :is(button,select), .kp-composer :is(button,textarea)')]
      .filter(node => node.getClientRects().length)
    const boxes = controls.map(node => node.getBoundingClientRect())
    const overlap = boxes.some((a,i) => boxes.slice(i+1).some(b =>
      a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom))
    const outside = boxes.filter(b => b.left < 0 || b.right > innerWidth).length
    const over = [document.documentElement,root,stage,item('.kp-chat-list'),item('.kp-composer'),answer]
      .map(node => node.scrollWidth - node.clientWidth)
    const measure = element => {
      const { width, height } = element.getBoundingClientRect()
      return [Math.round(width), Math.round(height)]
    }
    return {
      picture: root.dataset.illustration ?? null, dashboard: document.documentElement.dataset.dashboardLook ?? null,
      overflow: Math.max(...over), outside, overlap, stage: measure(stage), field: measure(field), composer: measure(input),
      toolbar: measure(item('.kp-chat-toolbar')),
      font: getComputedStyle(body).fontSize, artwork: getComputedStyle(stage, '::before').backgroundImage !== 'none',
      contrast: (Math.max(text,background) + 0.05) / (Math.min(text,background) + 0.05),
    }
  })
}

// Keep the device and viewport fixed. A short viewport can switch the shell
// to the phone layout and replace the toolbar under a pending scroll.
async function checkReadingPosition(page, visit) {
  await visit(keeperPath('mist', 'chat'), '.kp-chat-feed .kp-msg')
  const chat = page.locator('.kp-chat-main')
  const field = chat.locator('.kp-chat-picture')
  const messages = chat.locator('.kp-chat-feed .kp-msg')
  await messages.nth(23).waitFor()
  assert.equal(await messages.count(), 24)
  await page.evaluate(() => document.fonts.ready)
  const row = await messages.nth(8).elementHandle()
  await row.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await chat.getByTestId('chat-scroll-bottom').waitFor()
  const read = () => row.evaluate(node => ({
    top: node.getBoundingClientRect().top, scrollTop: node.closest('.kp-chat-list').scrollTop,
  }))
  const anchor = await read()
  assert.ok(anchor.scrollTop > 0)
  for (const id of ['lodge', 'machine', 'quiet']) {
    await field.selectOption(id)
    await page.locator(`.kp-chat-main[data-illustration="${id}"]`).waitFor()
    await waitForColours(chat)
    const position = await read()
    console.info('Reading position', id, anchor, position)
    assert.deepEqual(position, anchor)
  }
  await chat.locator('.kp-chat-jump').press('Enter')
  await messages.last().and(page.locator('[data-chat-landmark]:focus')).waitFor()
  assert.ok((await read()).scrollTop > anchor.scrollTop)
}

export async function inspectAnchor({ page, visit, journey, capture }) {
  const selector = {
    'anchor-illustrated': '.kp-chat-main[data-illustration] .kp-msg-head > span:first-child',
    'anchor-sender': '.kp-msg-head > span:first-child',
    'anchor-heading': '.kp-msg-head',
  }[journey]
  if (selector) await page.addStyleTag({ content: selector + ' { overflow-anchor: none }' })
  await visit(keeperPath('mist', 'chat'), '.kp-chat-feed .kp-msg')
  const chat = page.locator('.kp-chat-main')
  const field = chat.locator('.kp-chat-picture')
  const messages = chat.locator('.kp-chat-feed .kp-msg')
  await messages.nth(23).waitFor()
  assert.equal(await messages.count(), 24)
  const row = await messages.nth(8).elementHandle()
  const ready = async () => {
    await page.evaluate(async () => {
      await document.fonts.ready
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    })
  }
  const sample = () => row.evaluate(node => {
    const list = node.closest('.kp-chat-list')
    const box = a => a.getBoundingClientRect()
    const rows = Array.from(list.querySelectorAll('.kp-msg'))
    const earlier = rows.find(a => box(a).bottom > box(list).top)
    const head = earlier.querySelector('.kp-msg-head')
    const sender = head.querySelector('span:first-child')
    const glyph = document.createRange()
    glyph.selectNodeContents(sender)
    return { top: box(node).top, scroll: list.scrollTop, max: list.scrollHeight - list.clientHeight,
      list: [box(list).top, list.clientHeight, list.scrollHeight], previous: [box(rows[7]).top, box(rows[7]).height],
      visible: [rows.indexOf(earlier), box(earlier).top, box(earlier).height], head: [box(head).top, box(head).height],
      sender: [box(sender).top,box(sender).height,box(sender).width], glyph: box(glyph).top, font: getComputedStyle(sender).fontFamily,
      anchors: [getComputedStyle(sender).overflowAnchor, getComputedStyle(head).overflowAnchor, getComputedStyle(list).overflowAnchor],
      fonts: document.fonts.status, focus: document.activeElement.className, connected: node.isConnected }
  })
  for (const target of ['center', 'speaker']) {
    await ready()
    if (target === 'center') await row.evaluate(node => node.scrollIntoView({block:'center', behavior:'instant'}))
    else {
      await field.focus()
      await messages.nth(6).locator('.kp-msg-head > span:first-child').evaluate(node =>
        node.scrollIntoView({block:'start',behavior:'instant'}))
    }
    await chat.getByTestId('chat-scroll-bottom').waitFor()
    const before = await sample()
    console.info('Initial', journey, target, JSON.stringify(before))
    assert(before.scroll > 0 && before.scroll < before.max)
    const changed = []
    for (const id of new Set(['lodge', 'machine', 'quiet', ...PICTURE_IDS, ''])) {
      await field.selectOption(id)
      await page.locator(id ? '.kp-chat-main[data-illustration="' + id + '"]' : '.kp-chat-main:not([data-illustration])').waitFor()
      await waitForColours(chat)
      const frame = await sample()
      await ready()
      const settled = await sample()
      const moved = item => item.top !== before.top || item.scroll !== before.scroll
      assert(frame.connected && settled.connected)
      if (moved(frame) || moved(settled)) changed.push(id || 'reset')
      console.info('Reading line', journey, target, id || 'reset', JSON.stringify({frame,settled}))
      if (id === 'lodge') await capture(page, journey + '-' + target)
    }
    console.info('Moved', journey, target, JSON.stringify(changed))
  }
  await field.selectOption('quiet')
  const anchor = await sample()
  await chat.locator('.kp-chat-jump').press('Enter')
  await messages.last().and(page.locator('[data-chat-landmark]:focus')).waitFor()
  const after = await sample()
  assert(after.scroll > anchor.scroll)
  console.info('Jump', journey, anchor.scroll, after.scroll)
}

export async function checkConversations({ page, mobile, size, visit, choose, capture }) {
  // An explicit picture starts at the Keeper the user opened, even while
  // the server sends the same transcript and the dashboard stays unchanged.
  const address = keeperPath('dawn', 'chat')
  const chat = page.locator('.kp-chat-main')
  const field = chat.locator('.kp-chat-picture')
  const waitForPicture = async id => {
    if (id === null) await page.locator('.kp-chat-main:not([data-illustration])').waitFor()
    else await page.locator(`.kp-chat-main[data-illustration="${id}"]`).waitFor()
  }
  if (mobile) {
    // The Keeper owns the phone header while its detail is open. Choose
    // dashboard themes on the roster, then enter using the real row.
    const row = '[data-keeper-pane=list] .kp-roster-row[data-keeper=dawn]'
    for (const preset of [...PICTURE_THEMES, 'dark']) {
      await visit(ROUTE.keepers, row)
      await choose(preset)
      await page.locator(row).tap()
      await page.locator('[data-keeper-pane=detail] .kp-chat-feed .kp-msg').first().waitFor()
      assert.equal(await page.evaluate(() => location.hash), '#' + address)
      await waitForPicture(preset === 'dark' ? null : preset)
      assert.equal(await field.inputValue(), '')
    }
  } else {
    await checkReadingPosition(page, visit)
    await visit(ROUTE.lanes, '[data-testid=lanes-spotlight-card-dawn]')
    await page.getByRole('button', { name: '그림 선택' }).click()
    await page.getByTestId('lanes-look-lodge').click()
    const frame = page.getByTestId('lanes-look')
    await frame.locator('.lk-stage canvas').waitFor()
    const list = frame.getByRole('listbox')
    await list.focus()
    await page.keyboard.type('dawn')
    await page.keyboard.press('Enter')
    await frame.getByRole('dialog', { name: 'dawn' }).getByRole('link', { name: '대화 열기' }).click()
    await waitForPicture('lodge')
    assert.equal(await field.inputValue(), 'lodge')
    await page.reload()
    await waitForPicture('lodge')
    await field.selectOption('')
    await waitForPicture(null)
  }
  const draft = chat.locator('.kp-composer textarea.kp-textarea')
  const answer = chat.locator('.kp-msg[data-role=assistant]').first()
  await answer.waitFor()
  const original = await draft.elementHandle()
  const firstAnswer = await answer.elementHandle()
  const text = '작업 중인 초안. 전송하지 않음'
  await draft.fill(text)
  const originalSize = await answer.locator('.kp-msg-body').first().evaluate(el => getComputedStyle(el).fontSize)
  const kept = async () => {
    assert.ok(await draft.evaluate((el, was) => el === was, original), 'Preserve the live composer')
    assert.ok(await answer.evaluate((el, was) => el === was, firstAnswer), 'Preserve the transcript')
    assert.equal(await draft.inputValue(), text)
  }
  if (!mobile) {
    for (const id of PICTURE_THEMES) {
      await choose(id)
      await waitForPicture(id)
      await kept()
      assert.equal(await field.inputValue(), '')
    }
    await choose('dark')
    await waitForPicture(null)
  }

  const base = await readChat(chat)
  for (const id of PICTURE_IDS) {
    await field.selectOption(id)
    await waitForPicture(id)
    await kept()
    const current = await readChat(chat)
    console.info('Conversation', size, JSON.stringify(current))
    assert.equal(current.dashboard, null)
    assert.deepEqual(current.stage, base.stage, 'Keep the reading area stable')
    assert.deepEqual(current.toolbar, base.toolbar, 'Use one toolbar row when there is room')
    assert.equal(current.overflow, 0)
    assert.equal(current.outside, 0)
    assert(!current.overlap && current.artwork)
    assert.equal(current.font, originalSize)
    assert(current.contrast >= 4.5)
    assert(current.stage[1] > 0 && current.composer[0] > 0)
    if (mobile) assert(current.field[1] >= 44)
    const destination = { glass: '[data-role=user]', ink: '[data-role=assistant]', lodge: '[data-role=request_failure]',
      btop: '.kp-activity-single', quiet: '[data-role=assistant]', cult: '.kp-turn-progress',
      samguk: '[data-role=assistant]:has([data-testid=chat-reply-evidence])' }[id]
    if (destination) {
      const go = chat.locator('.kp-chat-jump')
      await go.focus()
      await go.press('Enter')
      const target = chat.locator('[data-chat-landmark]')
      await target.and(page.locator(':focus')).waitFor()
      assert.ok(await target.evaluate((el, selector) => el.matches(selector), destination), 'Expected ' + id + ' to focus ' + destination)
    }
    if (id === 'machine') assert.equal(await chat.locator('.kp-chat-jump').count(), 0)
    await capture(page, size + '-conversation-' + id)
  }

  if (mobile) {
    const viewport = page.viewportSize()
    await page.setViewportSize({ width: 320, height: 568 })
    await field.selectOption('lodge')
    await waitForPicture('lodge')
    await field.scrollIntoViewIfNeeded()
    const small = await readChat(chat)
    console.info('Small phone chat', JSON.stringify(small))
    assert(!small.overflow && !small.outside && !small.overlap)
    await capture(page, 'small-conversation-lodge')
    await page.setViewportSize(viewport)
  }
  await field.selectOption('lodge')
  await waitForPicture('lodge')
  const saved = await field.inputValue()
  await page.emulateMedia({ forcedColors: 'active' })
  await waitForPicture(null)
  assert.equal(await field.inputValue(), saved)
  await chat.locator('.kp-chat-jump').press('Enter')
  await chat.locator('[data-role=request_failure][data-chat-landmark]:focus').waitFor()
  await page.emulateMedia({ forcedColors: 'none' })
  await waitForPicture(saved)
  await field.selectOption('')
  await waitForPicture(null)
  await kept()

  // A personal Keeper with the same name uses a separate set of records.
  await visit(address + '?scope=personal', '[data-testid=ma-turn-failed]')
  const personal = page.getByTestId('ma-keeper-chat')
  const input = personal.locator('textarea.kp-textarea')
  await input.fill('나만의 초안')
  const wrote = await input.elementHandle()
  const picker = personal.locator('.kp-chat-picture')
  for (const [id, destination] of [
    ['lodge', '[data-testid=ma-turn-failed]'],
    ['ink', 'article[data-role=assistant]'],
    ['btop', null],
  ]) {
    await picker.selectOption(id)
    await waitForPicture(id)
    const jump = personal.locator('.kp-chat-jump')
    if (destination) {
      await jump.press('Enter')
      await personal.locator(destination + '[data-chat-landmark]:focus').waitFor()
    } else assert.equal(await jump.count(), 0)
    assert.equal(await input.inputValue(), '나만의 초안')
    assert.ok(await input.evaluate((node, original) => node === original, wrote))
    const available = await personal.locator('.kp-chat-list').evaluate(node => ({
      height: node.clientHeight, overflow: node.scrollWidth - node.clientWidth,
    }))
    console.info('Personal chat', size, id, available)
    assert.equal(available.overflow, 0)
    assert(available.height > 0)
    await capture(page, size + '-personal-' + id)
  }
  if (mobile) {
    await page.setViewportSize({ width: 320, height: 568 })
    await picker.selectOption('lodge')
    await waitForPicture('lodge')
    await personal.locator('.kp-chat-jump').press('Enter')
    const failed = personal.locator('[data-testid=ma-turn-failed]:focus')
    await failed.waitFor()
    const small = await personal.evaluate(root => {
      const list = root.querySelector('.kp-chat-list')
      const input = root.querySelector('textarea')
      const row = root.querySelector('[data-chat-landmark]')
      function reachesCentre(node) {
        const box = node.getBoundingClientRect()
        return node.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
      }
      return {
        height: list.clientHeight,
        overflow: Math.max(root.scrollWidth - root.clientWidth, list.scrollWidth - list.clientWidth),
        row: reachesCentre(row), input: reachesCentre(input),
      }
    })
    console.info('Small personal chat', JSON.stringify(small))
    assert.equal(small.overflow, 0)
    assert(small.row && small.input)
    await capture(page, 'small-personal-lodge')
  }
}
