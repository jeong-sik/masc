// The control page is outside /dashboard/. It observes the browser's
// notifications while the dashboard itself has no open windows.
import assert from 'node:assert/strict'
import { expect } from 'playwright/test'
import { DASHBOARD_WORKER_SCOPE, DASHBOARD_WORKER_URL, waitNoticeTag } from '../src/shell/notifications/wait-notice.ts'
import { ROUTE } from '../src/routes/paths.ts'

async function register(page, origin) {
  const cdp = await page.context().newCDPSession(page)
  cdp.on('ServiceWorker.workerErrorReported', ({ errorMessage }) => console.info('WPX worker-error', errorMessage.errorMessage))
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
  const [worker] = page.context().serviceWorkers()
  assert.ok(worker)
  console.info('WPX capability', await worker.evaluate(() => {
    self.seen = 0
    self.addEventListener('push', () => { self.seen += 1 })
    self.addEventListener('unhandledrejection', event => { self.pushError = String(event.reason) })
    return [self.isSecureContext, self.Notification?.permission, typeof self.navigator.locks, self.registration.scope]
  }))
  console.info('WPX raw', JSON.stringify(await page.evaluate(async scope => {
    const registration = await navigator.serviceWorker.getRegistration(scope)
    try {
      await registration.showNotification('control', { body: 'local', tag: 'local-check', lang: 'ko' })
      const active = await registration.getNotifications()
      const list = active.map(row => ({ title: row.title, lang: row.lang, tag: row.tag }))
      active.forEach(row => row.close())
      return { permission: Notification.permission, list }
    } catch (error) {
      return { permission: Notification.permission, error: String(error) }
    }
  }, scope)))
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
    }, { message: 'The registered worker shows ' + tag }).not.toBeNull().catch(async error => {
      console.info('WPX after push', JSON.stringify(await worker.evaluate(async () => ({
        received: self.seen, error: self.pushError,
        notices: (await self.registration.getNotifications()).map(n => [n.title, n.tag, n.lang]),
      }))))
      throw error
    })
    return shown
  }
}

export async function checkClosedWaitPush(context, origin) {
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
