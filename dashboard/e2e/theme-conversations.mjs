// One mounted conversation per viewport. Measure the actual controls, message
// contrast and the row reached by the keyboard while the user has an unsent draft.
import assert from 'node:assert/strict'
import { PICTURE_IDS } from '../src/lib/picture-names.ts'
import { PICTURE_THEMES } from '../src/lib/appearance-names.ts'
import { keeperPath, ROUTE } from '../src/routes/paths.ts'
import { resizeDashboard, waitForColours } from './theme-inspection.mjs'
import { checkPictureGallery, checkToolBookmark, choosePicture, linkedPicture } from './theme-chat-pictures.mjs'
import { checkScaledPictures } from './theme-scaled-pictures.mjs'
import { checkPhoneTabs } from './theme-mobile-navigation.mjs'
import { checkNarrowComposer } from './keeper-chat-reading.mjs'
import { inspectCheckpointCleanup } from './checkpoint-inspection.mjs'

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
  const list = chat.locator('.kp-chat-list')
  const field = chat.locator('.kp-chat-picture')
  const lastMessage = chat.locator('.kp-chat-feed [data-index="23"][data-chat-item-key="message:answer-11"] .kp-msg')
  await lastMessage.waitFor()
  assert.equal(await chat.locator('.kp-chat-feed [data-index="24"]').count(), 0)
  await page.evaluate(() => document.fonts.ready)
  const target = chat.locator('.kp-chat-feed [data-index="8"][data-chat-item-key="message:question-4"] .kp-msg')
  if (await target.count() === 0) {
    await list.evaluate(node => {
      node.scrollTop = Math.round(node.scrollHeight / 3)
    })
    await target.waitFor()
  }
  const waitFrames = () => page.evaluate(() => new Promise(resolve =>
    requestAnimationFrame(() => requestAnimationFrame(() => resolve(undefined)))))
  await waitFrames()
  const row = await target.elementHandle()
  await row.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await waitFrames()
  await chat.getByTestId('chat-scroll-bottom').waitFor()
  const read = () => row.evaluate(node => ({
    top: node.getBoundingClientRect().top, scrollTop: node.closest('.kp-chat-list').scrollTop,
  }))
  const anchor = await read()
  assert.ok(anchor.scrollTop > 0)
  for (const id of PICTURE_IDS) {
    await choosePicture(page, field, id)
    await page.locator(`.kp-chat-main[data-illustration="${id}"]`).waitFor()
    await waitForColours(chat)
    await page.evaluate(() => document.fonts.ready)
    const position = await read()
    console.info('Reading position', id, anchor, position)
    assert.deepEqual(position, anchor)
  }
  await choosePicture(page, field, 'quiet')
  await page.locator('.kp-chat-main[data-illustration="quiet"]').waitFor()
  assert.deepEqual(await read(), anchor)
  await chat.locator('.kp-chat-jump').press('Enter')
  await lastMessage.and(page.locator('[data-chat-landmark]:focus')).waitFor()
  assert.ok(await list.evaluate(node => node.scrollTop) > anchor.scrollTop)
}

async function checkPersonalBar(page, personal, size, capture) {
  const bar = personal.getByRole('region', { name: '개인 Keeper 대화 목록' })
  const active = bar.locator('[data-active="true"]')
  await active.scrollIntoViewIfNeeded()
  const area = await bar.evaluate(element => {
    const rect = element.getBoundingClientRect()
    const controls = Array.from(element.querySelectorAll('[data-active="true"] button'))
    const reachable = controls.filter(button => {
      const box = button.getBoundingClientRect()
      return box.top >= rect.top && box.bottom <= rect.bottom &&
        button.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    })
    return { height: element.clientHeight, clipped: element.scrollHeight - element.clientHeight,
      reachable: reachable.length, total: controls.length }
  })
  console.info('Personal conversation bar', size, area)
  assert.equal(area.clipped, 0)
  assert.ok(area.total > 0 && area.total === area.reachable)
  const remove = active.getByRole('button', { name: '삭제', exact: true })
  await capture(page, size + '-personal-controls')
  await remove.tap()
  await active.getByRole('button', { name: '취소' }).tap()
  await remove.waitFor()
}

async function checkPersonalCreation({ page, size, visit, capture }) {
  await visit(ROUTE.keepers + '?scope=personal', '[data-testid=ma-create-keeper-btn]')
  const open = page.getByTestId('ma-create-keeper-btn')
  const modal = page.getByTestId('ma-create-keeper-modal')
  const onDemand = modal.getByRole('radio', { name: '부를 때만' })
  const autonomous = modal.getByRole('radio', { name: '스스로 시작' })
  const instructions = modal.getByLabel('개별 지시문')
  const submit = modal.getByTestId('ma-create-keeper-submit')
  const checkSize = async () => {
    const counter = modal.getByTestId('ma-instructions-size')
    const visible = await counter.evaluate(node => {
      const panel = node.closest('.kp-create-fields')
      const boundary = panel.getBoundingClientRect()
      const box = node.getBoundingClientRect()
      return box.width > 0 && box.height > 0 && box.top >= boundary.top && box.bottom <= boundary.bottom &&
        box.left >= boundary.left && box.right <= boundary.right &&
        node.contains(document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2))
    })
    assert(visible, 'The instruction size must be visible without scrolling to the end of the form')
  }
  const path = '**/api/v1/auth/keepers'
  const attempted = []
  const refuse = route => {
    if (route.request().method() !== 'POST') return route.fallback()
    attempted.push(route.request().postDataJSON())
    return route.fulfill({ status: 409, json: { error: 'A different definition exists' } })
  }
  await page.route(path, refuse)
  try {
    await open.click()
    await modal.getByLabel('개인 Keeper 이름').fill('heron')
    assert(await onDemand.isChecked())
    await onDemand.press('ArrowRight')
    assert(await autonomous.isChecked())
    assert(await autonomous.evaluate(node => node === document.activeElement))
    // The server accepts at most 12 KiB of UTF-8 instructions.
    const byteLimit = 12 * 1024
    const atLimit = '한'.repeat(byteLimit / new TextEncoder().encode('한').length)
    await instructions.fill(atLimit + 'a')
    await modal.getByRole('alert').waitFor()
    assert(await submit.isDisabled())
    assert(await instructions.evaluate(field => {
      const error = document.getElementById(field.getAttribute('aria-errormessage'))
      return field.getAttribute('aria-invalid') === 'true' && error?.getAttribute('role') === 'alert'
    }))
    await checkSize()
    await capture(page, size + '-personal-over-limit')
    await instructions.fill(atLimit)
    await modal.getByRole('alert').waitFor({ state: 'detached' })
    assert(await submit.isEnabled())
    assert.deepEqual(attempted, [])
    await instructions.fill('일지를 정리합니다.')
    await checkSize()
    assert(await modal.locator('.kp-create-fields').evaluate(box => box.scrollWidth <= box.clientWidth))
    await capture(page, size + '-personal-activation')
    await submit.press('Enter')
    await modal.getByTestId('ma-create-keeper-error').waitFor()
    assert.deepEqual(attempted, [{
      keeper_id: 'heron', activation_mode: 'autonomous', instructions: '일지를 정리합니다.',
    }])
    assert(await autonomous.isChecked())
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'detached' })
    await open.click()
    assert(await onDemand.isChecked(), 'A new form must not inherit automatic turns')
    // The roster already has dawn. Only the server knows if its settings exist.
    const model = modal.getByRole('combobox')
    await modal.getByLabel('개인 Keeper 이름').fill('dawn')
    await modal.locator('select:disabled').waitFor()
    assert.equal(await model.inputValue(), '')
    await checkSize()
    assert(await modal.locator('.kp-create-fields').evaluate(box => box.scrollWidth <= box.clientWidth))
    await capture(page, size + '-personal-retry')
    await submit.press('Enter')
    await modal.getByTestId('ma-create-keeper-error').waitFor()
    assert.deepEqual(attempted.slice(1), [{ keeper_id: 'dawn', activation_mode: 'on_demand' }])
    await modal.getByLabel('개인 Keeper 이름').fill('tern')
    await modal.locator('select:enabled').waitFor()
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'detached' })
  } finally {
    await page.unroute(path, refuse)
  }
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
  const checkInherited = async id => {
    await waitForPicture(id)
    assert.equal(linkedPicture(page), '')
    await chat.locator('.kp-msg[data-role=assistant]').first().waitFor()
    const actual = await readChat(chat)
    console.info('Inherited chat', size, JSON.stringify(actual))
    assert.equal(actual.dashboard, id)
    assert.equal(actual.artwork, id !== null)
    assert.ok(actual.contrast >= 4.5)
    assert(!actual.overlap && !actual.outside && !actual.overflow)
    if (id) await capture(page, size + '-inherited-' + id)
  }
  if (mobile) {
    // The Keeper owns the phone header while its detail is open. Choose
    // dashboard themes on the roster, then enter using the real row.
    const row = '[data-keeper-pane=list] .kp-roster-row[data-keeper=dawn]'
    for (const preset of [...PICTURE_THEMES, 'dark']) {
      await visit(ROUTE.keepers, row)
      await choose(preset)
      await checkPhoneTabs(page, preset)
      await page.locator(row).tap()
      await page.locator('[data-keeper-pane=detail] .kp-chat-feed .kp-msg').first().waitFor()
      assert.equal(await page.evaluate(() => location.hash), '#' + address)
      await checkInherited(preset === 'dark' ? null : preset)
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
    assert.equal(linkedPicture(page), 'lodge')
    await page.reload()
    await waitForPicture('lodge')
    await choosePicture(page, field, '', mobile)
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
      await checkInherited(id)
      await kept()
    }
    // A linked conversation owns its picture until the reader clears it.
    await choosePicture(page, field, 'dusk', mobile)
    await choose('quiet')
    await waitForPicture('dusk')
    assert.equal(linkedPicture(page), 'dusk')
    assert.equal((await readChat(chat)).dashboard, 'quiet')
    await kept()
    await choosePicture(page, field, '', mobile)
    await waitForPicture('quiet')
    await chat.locator('.kp-chat-jump').press('Enter')
    assert.ok(await firstAnswer.evaluate(node => node === document.activeElement))
    await kept()
    await choose('dark')
    await waitForPicture(null)
  }

  const visible = await checkPictureGallery({ page, opener: field, mobile, name: size + '-chat-pictures', capture })
  assert(visible.includes('lodge') && visible.includes('btop') && !visible.includes('machine'))
  const base = await readChat(chat)
  for (const id of PICTURE_IDS) {
    await choosePicture(page, field, id, mobile)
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
      if (mobile) assert((await go.boundingBox()).height >= 44)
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
    await resizeDashboard(page, { width: 320, height: 568 })
    await choosePicture(page, field, 'lodge', mobile)
    await waitForPicture('lodge')
    await field.scrollIntoViewIfNeeded()
    await checkPictureGallery({ page, opener: field, mobile, name: 'small-chat-pictures', capture })
    const small = await readChat(chat)
    console.info('Small phone chat', JSON.stringify(small))
    assert(!small.overflow && !small.outside && !small.overlap)
    assert(small.field[1] >= 44 && (await chat.locator('.kp-chat-jump').boundingBox()).height >= 44)
    await kept()
    await capture(page, 'small-conversation-lodge')
    await checkNarrowComposer(page, capture, 'small')
    await resizeDashboard(page, viewport)
  }
  await choosePicture(page, field, 'lodge', mobile)
  await waitForPicture('lodge')
  const saved = linkedPicture(page)
  await page.emulateMedia({ forcedColors: 'active' })
  await waitForPicture(null)
  assert.equal(linkedPicture(page), saved)
  const forced = await checkPictureGallery({
    page, opener: field, mobile, name: size + '-contrast-pictures', contrast: true, capture,
  })
  assert(forced.includes('lodge'))
  await chat.locator('.kp-chat-jump').press('Enter')
  await chat.locator('[data-role=request_failure][data-chat-landmark]:focus').waitFor()
  await page.emulateMedia({ forcedColors: 'none' })
  await waitForPicture(saved)
  await checkToolBookmark(page, field, mobile)
  await waitForPicture(null)
  await kept()

  await inspectCheckpointCleanup(page, mobile, () => capture(page, size + '-checkpoint'))
  await kept()

  await checkPersonalCreation({ page, size, visit, capture })
  // A personal Keeper with the same name uses a separate set of records.
  await visit(address + '?scope=personal', '[data-testid=ma-turn-failed]')
  const personal = page.getByTestId('ma-keeper-chat')
  const input = personal.locator('textarea.kp-textarea')
  await input.fill('나만의 초안')
  const wrote = await input.elementHandle()
  if (mobile) await checkPersonalBar(page, personal, size, capture)
  const picker = personal.locator('.kp-chat-picture')
  const own = await checkPictureGallery({ page, opener: picker, mobile, name: size + '-personal-pictures', capture })
  assert(own.includes('lodge') && own.includes('ink') && !own.includes('btop'))
  for (const [id, destination] of [
    ['lodge', '[data-testid=ma-turn-failed]'],
    ['ink', 'article[data-role=assistant]'],
    ['btop', null],
  ]) {
    await choosePicture(page, picker, id, mobile)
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
    await resizeDashboard(page, { width: 320, height: 568 })
    await checkPersonalBar(page, personal, 'small', capture)
    await choosePicture(page, picker, 'lodge', mobile)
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
    assert.equal(await input.inputValue(), '나만의 초안')
    await capture(page, 'small-personal-lodge')
    await checkScaledPictures(page, visit, capture)
  }
}
