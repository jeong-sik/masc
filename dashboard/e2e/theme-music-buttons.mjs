// Some buttons around the score are put away until somebody takes them out.
const choosing = async (app, change) => {
  const menu = app.locator('[data-el=toolChoice]')
  await menu.locator('summary').click()
  await change(menu)
  await menu.locator('summary').click()
}
export const takeOut = (app, ...ids) => choosing(app, async menu => {
  for (const id of ids) await menu.locator('input[value="' + id + '"]').check()
})
export const putAway = (app, ...ids) => choosing(app, async menu => {
  for (const id of ids) await menu.locator('input[value="' + id + '"]').uncheck()
})
export const takeEveryOut = app => choosing(app, menu => menu.locator('[data-shelf=every]').click())
export const leaveFirst = app => choosing(app, menu => menu.locator('[data-shelf=first]').click())
