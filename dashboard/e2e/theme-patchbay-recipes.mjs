import assert from 'node:assert/strict'
import { parse } from 'smol-toml'
import { inJack } from '../src/lib/patchbay-address.ts'
import { openOfflineExample } from './offline-example.mjs'

export async function checkRecipeExample({ page, example, size, capture }) {
  if (size === 'phone') await page.setViewportSize({ width: 320, height: 720 })
  const unexpected = await openOfflineExample(page, example)
  await page.getByRole('link', { name: '업무 조합' }).click()
  const library = page.locator('.pb-recipes')
  const control = id => library.getByTestId('recipe-' + id)
  const activate = id => size === 'phone' ? control(id).tap() : control(id).click()
  const choose = (id, value) => control(id).selectOption(value)
  const show = async name => {
    await library.evaluate(root => root.scrollIntoView({ block: 'center', behavior: 'instant' }))
    const overflow = await library.evaluate(root => [document.documentElement, root,
      ...root.querySelectorAll('.pb-recipe-scroll,.pb-recipe-results,.pb-recipe-actions,.pb-recipe-controls'),
    ].filter(node => node.clientWidth && node.scrollWidth > node.clientWidth + 1).map(node => node.className))
    await capture(library, size + '-recipes-' + name)
    assert.deepEqual(overflow, [], 'Horizontal scrolling would hide controls in ' + name)
  }
  await control('search').waitFor()
  if (size === 'desktop') {
    await control('01').press('End')
    assert(await control('99').evaluate(el => document.activeElement === el))
    await control('99').press('Home')
  }
  await library.getByLabel('추천 출력이 모두 있는 조합').check()
  await library.getByLabel('모듈 분야와 기능').selectOption('합의 대조')
  await show('library')
  await control('search').fill('계약 법무')
  await activate('01')
  await show('contract')
  await activate('configure')
  assert(await control('apply').isDisabled())
  await choose('goal', 'rollout')
  await activate('fix')
  assert(await control('to-0').evaluate(el => document.activeElement === el))
  await choose('to-0', 'group:legal')
  await choose('to-1', 'group:finance')
  await choose('to-2', 'keeper:coordinator')
  await activate('back')
  await activate('configure')
  await show('recipients')
  await activate('apply')
  const result = page.locator('pre.recipe-example-toml')
  const first = parse(await result.innerText())
  assert.equal(first.patch.enabled, false)
  assert.deepEqual(first.cables.map(c => [c.when, c.to]), [
    ['goal:rollout', inJack('group:legal', 'dispatch_one')],
    ['goal:rollout', inJack('group:finance', 'dispatch_one')],
    ['any', inJack('keeper:coordinator', 'inbox')],
  ])
  await page.getByRole('button', { name: '다른 조합 이어 붙이기' }).click()
  await control('search').fill('공유 Mac')
  await activate('73')
  await activate('configure')
  await choose('mode', 'append')
  await choose('to-0', 'group:ops')
  await choose('to-1', 'group:qa')
  await activate('apply')
  const next = parse(await result.innerText())
  assert.deepEqual(next.patch, first.patch)
  assert.deepEqual(next.cables.slice(0, first.cables.length), first.cables)
  assert.deepEqual(next.cables.slice(first.cables.length).map(c => c.to),
    [inJack('group:ops', 'dispatch_one'), inJack('group:qa', 'dispatch_one')])
  assert.deepEqual(unexpected, [])
  console.info('Offline Patchbay recipes', size, 'kept both reviews and appended two notification routes')
}
