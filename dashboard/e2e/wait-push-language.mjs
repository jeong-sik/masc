// The control page is outside /dashboard/. It observes the browser's
// notifications while the dashboard itself has no open windows.
import assert from 'node:assert/strict'
import { expect } from 'playwright/test'
import { DASHBOARD_WORKER_SCOPE, DASHBOARD_WORKER_URL, waitNoticeTag } from '../src/shell/notifications/wait-notice.ts'
import { ROUTE } from '../src/routes/paths.ts'

async function register(page, origin) {
  const cdp = await page.context().newCDPSession(page)
  const scope = origin + DASHBOARD_WORKER_SCOPE
  let registrationId
  cdp.on('ServiceWorker.workerRegistrationUpdated', ({ registrations }) => {
    const registration = registrations.find(row => row.scopeURL === scope && !row.isDeleted)
    if (registration) registrationId = registration.registrationId
  })
  await cdp.send('ServiceWorker.enable')
  await page.evaluate(async ({ url, scope }) => {
    await navigator.serviceWorker.register(url, { scope })
  }, { url: DASHBOARD_WORKER_URL, scope })
  // waitForFunction checks a Promise for truthiness before it settles.
  // Read the browser state to completion on each attempt.
  await expect.poll(() => page.evaluate(async scope => {
    const registration = await navigator.serviceWorker.getRegistration(scope)
    return registration?.active?.state
  }, scope)).toBe('activated')
  assert.ok(registrationId, 'The local dashboard worker registered with Chromium')
  return async message => {
    await cdp.send('ServiceWorker.deliverPushMessage', {
      origin, registrationId, data: JSON.stringify(message),
    })
    let shown
    const tag = waitNoticeTag(message.path)
    await expect.poll(async () => {
      shown = await page.evaluate(async ({ scope, tag }) => {
        const registration = await navigator.serviceWorker.getRegistration(scope)
        const [notice] = await registration.getNotifications({ tag })
        if (!notice) return null
        const { title, body, lang, data } = notice
        notice.close()
        return { title, body, lang, data }
      }, { scope, tag })
      return shown
    }, { message: 'The registered worker shows ' + tag }).not.toBeNull()
    return shown
  }
}

export async function checkClosedWaitPush(browser, origin) {
  const context = await browser.newContext({ locale: 'en-GB' })
  try {
    const control = origin + '/observe-wait-push'
    const errors = []
    await context.route('**/*', route => {
      const url = new URL(route.request().url())
      if (url.origin !== origin) {
        errors.push('Unexpected origin for ' + url.pathname)
        return route.abort()
      }
      if (url.href === control) return route.fulfill({ contentType: 'text/html', body: '<title>Observer</title>' })
      return route.continue()
    })
    await context.grantPermissions(['notifications'], { origin })
    const observer = await context.newPage()
    await observer.goto(control)
    assert.equal(await observer.evaluate(() => Notification.permission), 'granted',
      'Chromium must allow notifications for the local test origin')
    const deliver = await register(observer, origin)
    const body = '어느 길로 갈까요?'
    for (const [lang, title] of [['en', 'Keeper question · dawn'], ['ko', '새 Keeper 질문 · dawn']]) {
      const dashboard = await context.newPage()
      dashboard.on('pageerror', error => errors.push(error.message))
      await dashboard.goto(`${origin}${DASHBOARD_WORKER_SCOPE}?lang=${lang}#${ROUTE.lanes}`)
      await expect.poll(() => dashboard.evaluate(async scope => {
        const code = await caches.match(scope + 'push-language')
        return [document.documentElement.lang, await code?.text()]
      }, DASHBOARD_WORKER_SCOPE)).toEqual([lang, lang])
      await dashboard.close()
      assert.deepEqual(context.pages().map(page => page.url()), [control])
      const path = ROUTE.workInbox + '/question-' + lang
      const source = 'asks'
      const shown = await deliver({ source, path, title: 'Question from dawn', body, labels: { keeper: 'dawn' } })
      assert.deepEqual(shown, { title, body, lang, data: { kind: 'wait', path, source } })
      console.info('Closed dashboard push', JSON.stringify(shown))
    }
    assert.deepEqual(errors, [])
  } finally {
    await context.close()
  }
}
