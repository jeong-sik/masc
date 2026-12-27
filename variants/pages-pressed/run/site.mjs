// Small pages in which everything can be pressed that a design may hold. Each tries to run something, too.
const trap = `<img src="nowhere.png" alt="" width="1" height="1" onerror="document.documentElement.setAttribute('data-ran', 'onerror')">
<script>document.documentElement.setAttribute('data-ran', 'script')</script>`
const page = (name, body, css = '') => `<!doctype html>
<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${name}</title>
<style>* { box-sizing: border-box } body { margin: 0; padding: 20px; font: 18px/1.5 sans-serif } a, button, summary, input, select, textarea { display: inline-block; margin: 6px; padding: 10px; font: inherit }
a:hover, button:hover { background: rgb(255, 220, 0) } :user-invalid { background: rgb(255, 190, 190); outline: 4px solid rgb(220, 0, 0) } ${css}</style></head>
<body><main data-page="${name}">${body}</main>${trap}</body></html>`

const links = page('links', `
<h1>links</h1>
<p><a id="go" href="menu.html">menu</a> <a id="deep" href="menu.html#today">today</a> <a id="query" href="menu.html?size=2">with a query</a> <a id="self" href="links.html">here</a> <a id="inside" href="#faq">faq</a></p>
<p><a id="gone" href="gift.html">gift</a> <a id="away" href="https://example.com/x">away</a> <a id="up" href="../menu.html">up and down</a> <a id="mail" href="mailto:somebody@example.com">mail</a> <a id="call" href="tel:010">call</a> <a id="js" href="javascript:document.documentElement.setAttribute('data-ran', 'a link')">runs</a></p>
<p><a id="fresh" href="menu.html" target="_blank">a new window</a> <a id="named" href="menu.html" target="other">a named window</a> <a id="top" href="menu.html" target="_top">top</a> <a id="down" href="menu.html" download>download</a></p>
<p style="width: 300px">Some words that come before it, and then <a id="broken" href="menu.html" style="display: inline; margin: 0; padding: 0">a link that is broken over the end of its line</a> and more.</p>
<p style="position: relative; width: 200px"><a id="covered" href="menu.html">covered</a><span id="lid" style="position: absolute; inset: 0; background: rgb(0 0 0 / .1)"></span></p>
<p style="position: relative; width: 200px"><a id="through" href="menu.html">seen through</a><span id="glass" style="position: absolute; inset: 0; background: rgb(0 0 0 / .1); pointer-events: none"></span></p>
<p><a id="card" href="menu.html" style="display: block"><b>a card</b><br><span>with two lines</span></a></p>
<svg width="200" height="60"><a id="drawn" href="menu.html"><rect width="200" height="60" fill="#0a7"/></a></svg>
<div style="width: 300px; overflow-x: auto; white-space: nowrap"><span style="display: inline-block; width: 900px">a wide row</span><a id="wide" href="menu.html">at the end of the row</a></div>
<p><button id="dead">does nothing</button> <span id="plain">plain words</span></p>
<div style="height: 2400px"></div>
<p><a id="far" href="menu.html">far down</a></p>
<section id="faq" style="height: 900px"><h2>faq</h2></section>`, 'html { scroll-behavior: smooth } #faq:target { background: rgb(0, 220, 220) }')

const menu = page('menu', `<h1>menu</h1><p><a id="back" href="links.html">back</a></p><div style="height: 1500px"></div><section id="today" style="height: 1200px"><h2>today</h2><a id="on" href="order.html">order</a></section>`, '#today:target { background: rgb(0, 220, 220) }')
const order = page('order', `<h1>order</h1><p><a id="back" href="menu.html">menu</a></p>`)
const confirm = page('confirm', `<h1>confirm</h1><p><a id="back" href="forms.html">forms</a></p>`)

const forms = page('forms', `
<form id="f" action="confirm.html">
  <p><label>email <input id="email" name="email" type="email" required></label> <label>name <input id="name" name="name" required minlength="2"></label></p>
  <p><label>plan <select id="plan" name="plan" required><option value="">choose</option><option value="month">month</option><option value="year">year</option></select></label> <label><input id="agree" type="checkbox" name="agree" required> agree</label></p>
  <p><button id="send">next</button> <button id="late" formnovalidate formaction="order.html">later</button></p>
</form>
<form id="post" action="confirm.html" method="post"><input name="q" value="1"> <button id="send-post">post</button></form>
<form id="none"><input name="q" value="1"> <button id="send-none">nowhere</button></form>
<form id="gone" action="gift.html"><input name="q" value="1"> <button id="send-gone">to a page that is not there</button></form>
<form id="out" action="https://example.com/take"><input name="q" value="1"> <button id="send-out">outside</button></form>
<form id="fresh" action="confirm.html" target="_blank"><input name="q" value="1"> <button id="send-fresh">in a new window</button></form>
<p><button id="beside" form="f">next, from outside of the form</button></p>`)

const things = page('things', `
<details id="one" name="q"><summary id="s1">one</summary><p>words <a id="in-one" href="menu.html">in one</a></p></details>
<details id="two" name="q"><summary id="s2">two</summary><p>words in two</p></details>
<p><button id="open-pop" popovertarget="pop">open the menu</button> <button id="shut-pop" popovertarget="pop" popovertargetaction="hide">shut it</button> <a id="beside" href="order.html">a link beside it</a></p>
<div id="pop" popover style="inset: auto; bottom: 20px; left: 20px; width: 260px; padding: 10px"><a id="in-pop" href="menu.html">in the popover</a> <button id="pop-x" popovertarget="pop" popovertargetaction="hide">x</button></div>
<div id="hand" popover="manual" style="inset: auto; bottom: 200px; left: 20px">by hand</div><button id="open-hand" popovertarget="hand">by hand</button>
<p><button id="open-ask" commandfor="ask" command="show-modal">pay</button> <button id="open-soft" commandfor="soft" command="show-modal">a soft one</button></p>
<dialog id="ask"><p>sure?</p><form method="dialog"><button id="no" value="no">no</button></form><button id="shut" commandfor="ask" command="close">shut</button> <a id="yes" href="confirm.html">yes</a></dialog>
<dialog id="soft" closedby="any" style="margin: auto auto 20px"><p>press beside me</p></dialog>
<p><label id="big-label"><input id="hidden-box" type="checkbox" style="position: absolute; opacity: 0; width: 0; height: 0; margin: 0; padding: 0"> a box that is drawn by its label</label></p>
<p><label><input id="box" type="checkbox"> box</label> <label><input id="r1" type="radio" name="r"> r1</label> <label><input id="r2" type="radio" name="r"> r2</label></p>
<p id="plain">plain words, a little further down</p><div style="height: 500px"></div>`)

const FIELDS = [
  ['email', '<input type="email">', 'mina@example.com'], ['text-had', '<input value="what stood here">', '김미나'], ['four', '<input maxlength="4">', '123456'], ['number', '<input type="number" max="9">', '12'],
  ['tel', '<input type="tel" pattern="010-[0-9]{4}-[0-9]{4}">', '010-1234-5678'], ['password', '<input type="password">', 'abc'], ['area', '<textarea></textarea>', '첫 줄\n둘째 줄'], ['rich', '<div contenteditable>was</div>', 'now'],
  ['date', '<input type="date">', '2026-12-28'], ['time', '<input type="time">', '08:30'], ['month', '<input type="month">', '2026-12'], ['local', '<input type="datetime-local">', '2026-12-28T08:30'],
  ['colour', '<input type="color">', '#ff8800'], ['range', '<input type="range" min="0" max="100">', '70'], ['choice', '<select><option value="">choose</option><option value="m">month</option><option value="y">year</option></select>', 'year'],
  ['list', '<input list="all"><datalist id="all"><option>one</option><option>two</option></datalist>', 'two'], ['file', '<input type="file">', 'a.txt'], ['box', '<input type="checkbox">', 'on'], ['read-only', '<input readonly value="fixed">', 'new'], ['off', '<input disabled value="fixed">', 'new'],
]
const fields = page('fields', `<form id="f" action="confirm.html">${FIELDS.map(([id, tag]) => `<p>${id} ${tag.replace(/^<(\w+)/, `<$1 id="${id}" name="${id}"`)}</p>`).join('\n')}<button id="send">next</button></form>`)

// What is pressed is brought to the middle of the screen, so what lies on top stands at its lower end.
export const site = new Map(Object.entries({ links, menu, order, confirm, forms, things, fields }))
export { FIELDS }
