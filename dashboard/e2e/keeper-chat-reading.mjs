import assert from 'node:assert/strict'
import { waitForColours } from './theme-inspection.mjs'

// Use the actual long draft and the in-flight turn. The error shortcut
// must bring readable text into view while the composer stays usable.
export async function checkNarrowComposer(page, capture, name) {
  const chat = page.locator('.kp-chat-main')
  const list = chat.locator('.kp-chat-list')
  const back = chat.getByTestId('chat-scroll-bottom')
  const draft = chat.locator('.kp-composer textarea.kp-textarea')
  const original = await draft.inputValue()
  const field = await draft.elementHandle()
  await chat.locator('.kp-chat-jump').press('Enter')
  await chat.locator('[data-role=request_failure][data-chat-landmark]:focus').waitFor()
  await back.waitFor()
  await waitForColours(chat)

  const measure = () => chat.evaluate(root => {
    const rect = selector => root.querySelector(selector).getBoundingClientRect()
    const log = rect('.kp-chat-list')
    const article = root.querySelector('[data-chat-landmark]')
    const message = article.getBoundingClientRect()
    const input = rect('.kp-composer textarea')
    const footer = rect('.kp-composer-footer')
    const button = rect('[data-testid=chat-scroll-bottom]')
    const controls = [...root.querySelectorAll('.kp-composer-footer button, .kp-composer textarea')]
    const hit = controls.every(control => {
      const r = control.getBoundingClientRect()
      return control.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
    })
    const actions = [...root.querySelectorAll('.kp-composer-meta button, .kp-composer-actions button')]
      .map(control => control.getBoundingClientRect().x)
    return {
      width: input.width, height: input.height, log: log.height, actions, hit,
      fullRow: input.left === footer.left && input.right === footer.right && input.bottom <= footer.top,
      outside: button.top >= log.bottom,
      button: [button.width, button.height],
      visible: message.top >= log.top && message.bottom <= log.bottom &&
        article.contains(document.elementFromPoint(message.left + message.width / 2, message.top + message.height / 2)),
      overflow: Math.max(root.scrollWidth - root.clientWidth, document.documentElement.scrollWidth - innerWidth),
    }
  })
  const before = await measure()
  console.info('Narrow composer', name, JSON.stringify(before))
  await capture(page, name + '-reading')
  assert(before.fullRow && before.outside && before.visible && before.hit && !before.overflow)
  assert(before.button.every(length => length >= 44))

  // Keep the order of browser events with the layout that each one saw.
  // A late scroll and an actual move up can leave the same final screenshot.
  const reading = await list.evaluateHandle(log => {
    const events = []
    const field = log.closest('.kp-chat-main').querySelector('.kp-composer textarea')
    function record(kind) {
      const tail = log.querySelector('.kp-chat-feed').lastElementChild
      events.push({ kind, top: log.scrollTop, height: log.clientHeight, total: log.scrollHeight,
        below: log.getBoundingClientRect().bottom - tail.getBoundingClientRect().bottom })
    }
    const moved = () => record('scroll')
    const editing = event => record(event.type)
    const resized = new ResizeObserver(() => record('resize'))
    field.addEventListener('beforeinput', editing)
    field.addEventListener('input', editing)
    log.addEventListener('scroll', moved)
    resized.observe(log)
    return () => {
      resized.disconnect()
      field.removeEventListener('beforeinput', editing)
      field.removeEventListener('input', editing)
      log.removeEventListener('scroll', moved)
      record('finish')
      return events
    }
  })
  // Growing the draft reduces the list height but leaves the feed unchanged.
  const endVisible = () => page.waitForFunction(() => {
    const list = document.querySelector('.kp-chat-main .kp-chat-list')
    const tail = list.querySelector('.kp-chat-feed').lastElementChild
    const bottom = tail.getBoundingClientRect().bottom
    const area = list.getBoundingClientRect()
    return bottom > area.top && bottom <= area.bottom
  })
  const expanded = [original, '확인할 항목', '답변을 읽는 중', '아직 전송하지 않음'].join('\n')
  try {
    await back.tap()
    await back.waitFor({ state: 'detached' })
    await list.and(page.locator(':focus')).waitFor()
    const actions = await chat.locator('.kp-composer-meta button, .kp-composer-actions button')
      .evaluateAll(controls => controls.map(control => control.getBoundingClientRect().x))
    assert.deepEqual(actions, before.actions, 'The return button must not move send or attach')
    assert.equal(await draft.inputValue(), original)
    await endVisible()
    await draft.fill(expanded)
    await endVisible()
  } finally {
    console.info('Reading after return', name, JSON.stringify(await reading.evaluate(finish => finish())))
    await reading.dispose()
  }
  await capture(page, name + '-writing')
  const after = await draft.evaluate(el => ({
    height: el.getBoundingClientRect().height,
    remaining: document.querySelector('.kp-chat-main .kp-chat-list').clientHeight,
  }))
  console.info('Writing at end', name, JSON.stringify(after))
  assert(after.remaining > 0)
  assert.equal(await back.count(), 0)
  await draft.fill(original)
  await endVisible()

  // Return and edit in the same task, before the browser can dispatch scroll.
  await list.evaluate(log => { log.scrollTop = 0 })
  await back.evaluate((button, text) => {
    const field = button.closest('.kp-composer').querySelector('textarea')
    button.click()
    field.value = text
    field.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }))
  }, expanded)
  await page.waitForFunction(height =>
    document.querySelector('.kp-chat-main .kp-chat-list').clientHeight === height, after.remaining)
  await endVisible()
  const atReturn = await list.evaluate(log => ({
    top: log.scrollTop, height: log.clientHeight,
    below: log.getBoundingClientRect().bottom -
      log.querySelector('.kp-chat-feed').lastElementChild.getBoundingClientRect().bottom,
  }))
  console.info('Immediate edit', name, JSON.stringify(atReturn))
  assert.equal(await back.count(), 0)
  assert.equal(await draft.inputValue(), expanded)
  await draft.fill(original)
  await endVisible()
  assert(await draft.evaluate((el, previous) => el === previous, field))
  assert.equal(await draft.inputValue(), original)
}
