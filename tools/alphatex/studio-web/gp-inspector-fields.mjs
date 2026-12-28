import { makeOption } from './gp-option.mjs'

export function element(parent, tag, text) {
  const node = document.createElement(tag)
  if (text !== undefined) node.textContent = text
  parent.append(node)
  return node
}
export function button(parent, id, title, run) {
  const node = element(parent, 'button', title)
  node.type = 'button'
  node.dataset.gpAction = id
  node.onclick = run
  return node
}
export function group(host, label) {
  const area = element(host, 'fieldset')
  element(area, 'legend', label)
  return area
}
export function box(parent, key, label, value, options) {
  const row = element(parent, 'label', label)
  const el = element(row, options ? 'select' : 'input')
  el.dataset.gpField = key
  if (options) {
    if (!Object.hasOwn(options, String(value))) el.append(makeOption('기존 값 · ' + value, value))
    for (const [value, name] of Object.entries(options)) el.append(makeOption(name, value))
  }
  else if (typeof value === 'number') el.type = 'number'
  else if (typeof value === 'boolean') el.type = 'checkbox'
  if (typeof value === 'boolean') el.checked = value
  else el.value = String(value)
  return el
}
export const number = el => el.value === '' ? NaN : Number(el.value)
export const withNone = options => ({ '': '없음', ...options })
