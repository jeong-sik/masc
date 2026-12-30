// Most tools of the GP editor are folded until 더 보기 is pressed.
export async function openTab(editor, key, act = 'click') {
  const tab = editor.locator('nav[data-gp=tabs] [data-panel="' + key + '"]')
  if (!(await tab.isVisible())) await editor.locator('[data-gp=moreTabs]').click()
  await tab[act]()
}
