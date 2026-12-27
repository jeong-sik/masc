// An app of three screens that draws itself: everything on them is made by this script.
const app = document.querySelector('#app')
const LOAVES = [
  ['호밀 사워도우', 9800, '/pictures/oven.png', '어제 저녁 여덟 시에 반죽했어요.'], ['깨 식빵', 6500, '/pictures/seeds.png', '두 덩이씩 구워요.'],
  ['무화과 캄파뉴', 11200, '/pictures/fig.png', '무화과가 떨어지면 끝나요. 이번 주에는 목요일까지 있을 것 같아요.'], ['소금빵', 3200, '/pictures/salt.png', '오후 세 시에 한 번 더 나와요.'],
]
const el = (name, given = {}, ...inside) => {
  const { data = {}, ...rest } = given, made = Object.assign(document.createElement(name), rest)
  for (const [key, value] of Object.entries(data)) made.setAttribute(key, value)
  made.append(...inside)
  return made
}

// Rules that no text has: into a style element, one by one, and as a sheet that a script made.
const made = document.querySelector('#made').sheet
made.insertRule('.chip { display: inline-block; padding: 2px 10px; border-radius: 99px; background: color-mix(in srgb, var(--loaf) 18%, var(--sheet)); font-size: 13px }')
made.insertRule('.chip::before { content: "● "; color: var(--loaf) }', 1)
const adopted = new CSSStyleSheet()
adopted.replaceSync('.note { background: var(--sheet); padding: 12px 16px; border-left: 4px solid var(--loaf); max-width: 420px } .ticket { border: 3px dashed var(--loaf); border-top: 0; width: 160px; height: 60px }')
document.adoptedStyleSheets = [adopted]

customElements.define('shelf-tag', class extends HTMLElement {
  connectedCallback() {
    const root = this.attachShadow({ mode: 'open' }), own = new CSSStyleSheet()
    own.replaceSync(':host { display: block; width: 160px; height: 60px; background: #2b5d8a; color: white } b { display: block; padding: 8px }')
    root.adoptedStyleSheets = [own]
    root.append(el('b', {}, '선반 이름표'))
  }
})

/** Bars of the hours of a day, painted by a script. */
function chart() {
  const canvas = el('canvas', { className: 'chart', width: 302, height: 102 }), pen = canvas.getContext('2d')
  const ink = getComputedStyle(document.documentElement).getPropertyValue('--loaf')
  ;[12, 40, 78, 96, 61, 33, 47, 88, 52, 20].forEach((high, hour) => { pen.fillStyle = hour === 3 ? ink : '#b9a184'; pen.fillRect(6 + hour * 29, 100 - high, 20, high) })
  pen.strokeStyle = ink; pen.beginPath(); pen.moveTo(0, 101); pen.lineTo(302, 60); pen.stroke()
  return canvas
}
/** A picture that has no address of its own: made here, and shown by a `blob:`. */
async function stamp() {
  const canvas = Object.assign(document.createElement('canvas'), { width: 48, height: 48 }), pen = canvas.getContext('2d')
  pen.fillStyle = '#7b2d12'; pen.arc(24, 24, 22, 0, 7); pen.fill(); pen.fillStyle = '#fff3dc'; pen.fillRect(14, 21, 20, 6)
  const image = new Image()
  image.src = URL.createObjectURL(await new Promise(done => canvas.toBlob(done)))
  await image.decode()
  return image
}

const SCREENS = {
  async today() {
    const cards = LOAVES.map(([name, price, src, words], i) => el('article', { className: 'card odd:tilt', data: { 'data-loaf': i } },
      el('img', { src, alt: name, data: { 'data-lossy': '' } }), el('h2', {}, name), el('p', { className: 'price' }, price.toLocaleString('ko')), el('p', {}, words)))
    // Neither the sheet nor the pictures of another origin can be read by a script here.
    const elsewhere = document.querySelector('link[href*="foreign"]').href.replace('foreign.css', 'label.png')
    const label = el('img', { src: elsewhere, alt: '다른 곳의 라벨', width: 96, data: { 'data-lost': '' } })
    return [el('section', { className: 'cards' }, ...cards),
      el('section', { className: 'row' }, chart(), await stamp(), el('img', { src: '/pictures/oven.svg', alt: '오븐' }), el('span', { className: 'chip' }, '방금 나옴'), el('i', { className: 'sticker' }), el('i', { className: 'crust' }), el('i', { className: 'crumb' }),
        el('i', { style: `width:60px;height:38px;background-image:url(${elsewhere})`, data: { 'data-lost': '' } })),
      el('section', { className: 'row' }, el('div', { style: 'width:220px;height:44px;overflow:hidden', data: { 'data-lost': '' } }, el('div', { className: 'partner' }, '이웃 가게가 만든 띠')), label,
        el('a', { href: '/bill?key=address-of-a-bill-5521', className: 'note' }, '계산서는 저녁 일곱 시에 한꺼번에 보내요.'))]
  },
  async order() {
    const field = (name, input, className = '') => el('label', { className }, name, input)
    const form = el('form', { className: 'form' },
      field('이름', el('input', { name: 'who', placeholder: '받는 분' })), field('찾는 날', el('select', { name: 'day' }, ...['오늘', '내일', '토요일'].map(day => el('option', {}, day)))),
      field('비밀번호', el('input', { name: 'pass', type: 'password', autocomplete: 'current-password', data: { 'data-lost': '' } })), field('다시 보기로 바꾼 비밀번호', el('input', { name: 'password-seen', type: 'text', data: { 'data-lost': '' } })),
      field('남길 말', el('textarea', { name: 'words' }), 'wide'), el('label', { className: 'tick' }, el('input', { type: 'checkbox', name: 'cut' }), el('span', {}, '썰어 주세요')),
      el('label', { className: 'tick' }, el('input', { type: 'radio', name: 'bag', value: 'paper' }), el('span', {}, '종이봉투')), el('input', { type: 'submit' }),
      el('input', { type: 'hidden', name: 'csrf', value: 'token-in-a-field-9042' }), el('button', { className: 'button', type: 'button' }, '주문하기'))
    const asked = el('dialog', { id: 'asked' }, el('h2', {}, '이대로 주문할까요?'), el('p', {}, '내일 아침 여덟 시부터 찾을 수 있어요.'), el('button', { className: 'button' }, '네, 주문할게요'))
    form.querySelector('button').addEventListener('click', () => asked.showModal())
    return [form, asked]
  },
  async shelf() {
    const more = el('div', { id: 'more', popover: 'auto' }, el('strong', {}, '선반에 남은 빵'), el('p', {}, '호밀 둘, 깨 식빵 하나. 문 닫기 전에는 반값이에요.'))
    const open = el('button', { className: 'button' }, '남은 빵 보기')
    open.addEventListener('click', () => more.togglePopover())
    return [el('section', { className: 'row', style: 'padding-top:24px' }, open, el('div', { style: 'flex:none;width:160px;height:60px', data: { 'data-lost': '' } }, el('shelf-tag', { data: { 'data-lost': '' } })), el('div', { className: 'ticket' }),
        el('iframe', { src: '/map.html?key=address-of-a-map-7714', width: 120, height: 60, data: { 'data-lost': '' } })), more,
      el('details', { className: 'note', open: true, style: 'margin:0 24px' }, el('summary', {}, '아침에 할 일'), el('ol', {}, el('li', {}, '오븐 예열'), el('li', {}, '간판 불 켜기')))]
  },
}
const NAMES = { today: '오늘 빵', order: '주문', shelf: '선반' }
async function show() {
  const now = location.hash.slice(2).split('?')[0] || 'today'
  const nav = el('nav', {}, ...Object.entries(NAMES).map(([key, name]) => el('a', { href: `#/${key}`, data: key === now ? { 'aria-current': 'page' } : {} }, name)))
  app.replaceChildren(el('header', { className: 'top' }, el('h1', {}, '느린 빵집'), nav, el('small', {}, '열두 덩이 남음')), el('main', {}, ...await SCREENS[now]()))
  document.body.dataset.ready = now
}
addEventListener('hashchange', show)
void show()
