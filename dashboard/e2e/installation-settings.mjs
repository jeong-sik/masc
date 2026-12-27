import assert from 'node:assert/strict'

// A closed disclosure can retain layout boxes in WebKit. Check the
// disclosure itself and try to focus its controls on both sides of opening.
export async function checkClosedInstallation(page) {
  const logs = page.getByTestId('addon-installation-logs')
  const impact = page.getByTestId('addon-impact')
  const settings = page.locator('details.la-fold').filter({ has: impact }).filter({ has: logs })
  const summary = settings.locator(':scope > summary')
  const controls = [logs.locator(':scope > summary'), impact.locator('button').first()]

  async function checkAccess(open) {
    assert.equal(await settings.evaluate(fold => fold.open), open, 'Installation settings disclosure')
    for (const control of controls) {
      const focused = await control.evaluate(el => {
        el.focus({ preventScroll: true })
        return document.activeElement === el
      })
      assert.equal(focused, open, 'Only an open installation panel should receive focus in ' + control)
    }
  }

  await summary.waitFor()
  await checkAccess(false)
  return {
    impact,
    async checkOpened() {
      await summary.and(page.locator(':focus')).waitFor()
      await logs.waitFor()
      await impact.waitFor()
      await checkAccess(true)
    },
  }
}
