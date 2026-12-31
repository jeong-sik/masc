// Execute the shipped elements observation script against a small DOM fixture.
// Real browser behavior and native action effects are not exercised here.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');

const root = path.resolve(__dirname, '..');
const nativeScript = fs.readFileSync(path.join(root, 'assets/browser/page-elements.js'), 'utf8');

function fixture() {
  function element(tag, attrs = {}, properties = {}) {
    return {
      localName: tag, nodeType: 1, parentElement: null, children: [],
      innerText: '', disabled: false,
      type: tag === 'input' ? (attrs.type || 'text') : undefined,
      getAttribute(name) { return attrs[name] ?? null; },
      getClientRects() { return [{}]; },
      matches(selector) {
        assert.equal(selector, ':disabled');
        return this.disabled || this.disabledByFieldset || false;
      },
      ...properties,
    };
  }
  const html = element('html');
  const body = element('body');
  html.children = [body];
  body.parentElement = html;
  const text = element('input', { value: 'original attribute' }, { value: 'current edit' });
  const check = element('input', { type: 'checkbox' },
    { value: 'agree', checked: true, indeterminate: true });
  const radio = element('input', { type: 'radio', checked: '' },
    { value: 'second', checked: false });
  const area = element('textarea', {}, { value: 'current\nmultiline', readOnly: true });
  const password = element('input', { type: 'password' });
  const file = element('input', { type: 'file' });
  for (const control of [password, file]) {
    Object.defineProperty(control, 'value', {
      get() { throw new Error('sensitive input value was accessed'); },
    });
  }
  const select = element('select', {}, { value: 'published-id', multiple: true });
  const disabledGroup = element('optgroup', {}, { disabled: true, parentElement: select });
  select.options = [
    { value: 'draft-id', label: '초안', selected: false, disabled: false, parentElement: select },
    { value: 'published-id', label: 'Published', selected: true, disabled: false, parentElement: select },
    { value: 'locked-id', label: 'Locked', selected: true, disabled: false, parentElement: disabledGroup },
  ];
  const inheritedDisabled = element('input', {}, { value: 'locked', disabledByFieldset: true });
  const controls = [text, check, radio, area, password, file, select, inheritedDisabled];
  body.children = controls;
  for (const control of controls) control.parentElement = body;
  return {
    text,
    context: {
      document: { title: 'Control fixture', querySelectorAll: () => controls },
      location: { href: 'https://example.invalid/form' },
      getComputedStyle: () => ({ visibility: 'visible' }),
    },
  };
}

const plain = value => JSON.parse(JSON.stringify(value));

const answerLimit = 2 * 1024 * 1024;
function runNative(context, args = {}) {
  const input = JSON.stringify({ answerLimit, ...args });
  return plain(vm.runInNewContext(`(function () {${nativeScript}})(${input})`, context));
}

function checkControls(observation) {
  assert.equal(observation.total, 8);
  assert.equal(observation.truncated, false);
  const [text, checkbox, radio, area, password, file, select, disabled] = observation.elements;
  assert.equal(text.type, 'text');
  assert.equal(text.value, 'current edit');
  assert.equal(checkbox.value, 'agree');
  assert.equal(checkbox.checked, true);
  assert.equal(checkbox.indeterminate, true);
  assert.equal(radio.checked, false, 'current property wins over checked attribute');
  assert.equal(area.value, 'current\nmultiline');
  assert.equal(area.readOnly, true);
  assert.equal(Object.hasOwn(password, 'value'), false);
  assert.equal(Object.hasOwn(file, 'value'), false);
  assert.equal(select.value, 'published-id');
  assert.equal(select.multiple, true);
  assert.deepEqual(select.options, [
    { value: 'draft-id', label: '초안', selected: false, disabled: false },
    { value: 'published-id', label: 'Published', selected: true, disabled: false },
    { value: 'locked-id', label: 'Locked', selected: true, disabled: true },
  ]);
  assert.equal(disabled.disabled, true, 'inherited fieldset disability is observed');
  assert.equal(new Set(observation.elements.map(item => item.selector)).size, 8);
}

test('native elements expose actionable current states without sensitive values', () => {
  const { context, text } = fixture();
  checkControls(runNative(context));
  text.value = 'later edit';
  assert.equal(runNative(context).elements[0].value, 'later edit');
});

test('ancestor visibility stays correct and is refreshed for each observation', () => {
  const { context, text } = fixture();
  const body = text.parentElement;
  const html = body.parentElement;
  let hidden = null, visibility = null;
  const calls = new Map();
  context.getComputedStyle = element => {
    calls.set(element, (calls.get(element) || 0) + 1);
    return { display: element === hidden ? 'none' : 'block', opacity: '1',
      visibility: element === visibility ? 'hidden' : 'visible' };
  };
  for (const ancestor of [null, body, html, null]) {
    hidden = ancestor;
    calls.clear();
    const native = runNative(context);
    assert.equal(native.total, ancestor ? 0 : 8, 'ancestor display and later changes reach the observation');
    console.log(JSON.stringify({ hiddenAncestor: ancestor?.localName ?? null,
      nativeStyleReads: [...calls.values()].reduce((a, b) => a + b, 0) }));
  }
  visibility = body;
  assert.equal(runNative(context).total, 8, 'a descendant can override inherited visibility');
  visibility = text;
  assert.equal(runNative(context).total, 7, 'the control own visibility still hides it');
  hidden = null;
  context.getComputedStyle = element => ({ display: 'block', visibility: 'visible',
    opacity: element === html ? '0' : '1' });
  assert.equal(runNative(context).total, 0, 'an opacity-zero ancestor hides every descendant');
});

// A cut through a surrogate pair leaves half a character. JSON then carries
// an escape that a strict reader refuses, and the whole inventory is lost.
test('element text is cut by code point, never through a surrogate pair', () => {
  const { context, text } = fixture();
  const cut = () => runNative(context).elements[0].text;
  text.innerText = 'a'.repeat(499) + '\u{1F600}' + 'tail';
  {
    const value = cut();
    assert.equal(value.isWellFormed(), true);
    assert.equal(Array.from(value).length, 500);
    assert.equal(value.endsWith('\u{1F600}'), true);
  }
  // 500 two-unit characters fill the 1000 units that are split, and a 501st
  // starts right after them.
  text.innerText = '\u{1F600}'.repeat(501);
  assert.equal(cut(), '\u{1F600}'.repeat(500));
  text.innerText = 'short \u{1F600}';
  assert.equal(cut(), 'short \u{1F600}');
});

// [within] is read by the page's CSS engine. The fixture stands in for it with
// a table of selectors: each names the elements it matches, and one is not CSS.
function scope(context, containers) {
  const controls = context.document.querySelectorAll();
  context.document.querySelectorAll = selector => {
    if (selector.startsWith('a[href]')) return controls;
    if (selector === 'nav((') throw new SyntaxError('not a selector');
    return containers[selector] ?? [];
  };
}

test('within keeps the controls inside the matched elements', () => {
  const { context, text } = fixture();
  const body = text.parentElement;
  const controls = body.children;
  const [first, second, ...rest] = controls;
  const nav = { localName: 'nav', nodeType: 1, parentElement: body, children: [first, second],
    getAttribute() { return null; } };
  first.parentElement = nav;
  second.parentElement = nav;
  body.children = [nav, ...rest];
  scope(context, { nav: [nav], '#agree': [second], '#missing': [] });
  const read = within => runNative(context, { within });

  const inNav = read('nav');
  assert.equal(inNav.within, 'nav');
  assert.equal(inNav.withinMatches, 1);
  assert.equal(inNav.total, 2);
  assert.deepEqual(inNav.elements.map(item => item.value), ['current edit', 'agree']);

  const itself = read('#agree');
  assert.equal(itself.total, 1, 'a control that matches within counts');
  assert.equal(itself.elements[0].value, 'agree');

  const none = read('#missing');
  assert.equal(none.withinMatches, 0);
  assert.equal(none.total, 0);

  const whole = runNative(context);
  assert.equal(Object.hasOwn(whole, 'within'), false);
  assert.equal(Object.hasOwn(whole, 'withinMatches'), false);
  assert.equal(whole.total, 8);
});

test('an invalid within is refused, never read as the whole page', () => {
  const { context } = fixture();
  scope(context, {});
  assert.throws(() => runNative(context, { within: 'nav((' }), /invalid_css_selector/);
});

// The page's CSS engine answers which elements an id selects. The fixture
// lists them; CSS.escape is the identity for the plain ids used here.
function ids(context, byId) {
  const controls = context.document.querySelectorAll();
  context.CSS = { escape: id => id };
  context.document.querySelectorAll = selector =>
    selector.startsWith('#') ? (byId[selector.slice(1)] ?? []) : controls;
}

test('a selector starts at the nearest id no other element carries', () => {
  const { context, text } = fixture();
  const body = text.parentElement;
  const [first, second, third] = body.children;
  body.id = 'form';
  first.id = 'twice';
  second.id = 'agree';
  third.id = 'twice';
  ids(context, { form: [body], agree: [second], twice: [first, third] });
  const native = runNative(context);
  assert.equal(native.elements[0].selector, '#form > input:nth-of-type(1)', 'a shared id is not an anchor');
  assert.equal(native.elements[1].selector, '#agree', 'a control with its own unique id needs no path');
  assert.equal(native.elements[2].selector, '#form > input:nth-of-type(3)');
  assert.equal(new Set(native.elements.map(item => item.selector)).size, 8);
});


test('explicit selectors observe custom rows inside within without exposing hidden nodes or values', () => {
  const {context, text} = fixture();
  const body = text.parentElement;
  const row = (label, parent = body) => ({
    localName:'div', nodeType:1, parentElement:parent, children:[], innerText:label,
    getAttribute(key) { return key === 'role' ? 'row' : null; },
    getClientRects() { return [{}]; }, matches() { return false; },
  });
  const inside = row('Inside'), outside = row('Outside');
  const hidden = row('Hidden'); hidden.getClientRects = () => [];
  const nav = row('Rows'); nav.children = [inside, hidden];
  inside.parentElement = hidden.parentElement = nav;
  body.children.push(nav, outside);
  scope(context, {nav:[nav], '[role=row]':[inside,outside,hidden],
    'input[type=password]':[body.children[4]]});
  for (const args of [{selector:'[role=row]'}, {within:'nav',selector:'[role=row]'},
      {within:'#missing',selector:'[role=row]'}, {selector:'#missing'},
      {selector:'input[type=password]'}]) {
    const native = runNative(context,args);
    if (args.selector === '[role=row]') {
      assert.equal(native.selectorMatches,3);
      assert.deepEqual(native.elements.map(e=>e.text),
        args.within === '#missing' ? [] : args.within ? ['Inside'] : ['Inside','Outside']);
    } else if (args.selector === '#missing') assert.equal(native.total,0);
    else assert.equal(Object.hasOwn(native.elements[0],'value'),false);
  }
  assert.throws(()=>runNative(context,{selector:'nav(('}),/invalid_css_selector/);
});

// The connection passes how many UTF-16 units one answer can hold, and answers
// nothing at all past that.
const units = observation => JSON.stringify(observation).length;

test('one large value is left out and named, and every control is still listed', () => {
  const { context, text } = fixture();
  const [, , , area, , , select] = text.parentElement.children;
  text.value = 'x'.repeat(9 * 1024 * 1024);
  select.options = Array.from({ length: 40_000 }, (_, index) =>
    ({ value: `id-${index}`, label: `Choice ${index}`, selected: false, disabled: false }));
  area.value = 'draft '.repeat(10_000);
  const observation = runNative(context);
  assert.ok(units(observation) <= answerLimit, `${units(observation)} units`);
  assert.equal(observation.total, 8);
  const [first, check, , draft, , , choices] = observation.elements;
  assert.deepEqual(first.omitted, ['value']);
  assert.equal(Object.hasOwn(first, 'value'), false, 'a cut value would read as the whole one');
  assert.deepEqual(choices.omitted, ['options']);
  assert.equal(choices.value, 'published-id', 'the chosen value is still there');
  assert.equal(draft.value, area.value, 'a long draft is read back whole');
  assert.equal(Object.hasOwn(draft, 'omitted'), false);
  assert.equal(Object.hasOwn(check, 'omitted'), false);
});

test('an answer that fits holds every value, however large one is', () => {
  const { context, text } = fixture();
  const [, check, , area] = text.parentElement.children;
  check.href = 'data:text/plain,' + 'z'.repeat(1_048_500);
  area.value = 'y'.repeat(900_000);
  const observation = runNative(context);
  assert.ok(units(observation) <= answerLimit);
  assert.equal(observation.elements[1].href, check.href);
  assert.equal(observation.elements[3].value, area.value);
  assert.equal(observation.elements.some(item => Object.hasOwn(item, 'omitted')), false);
});

test('the largest goes first, and only until the rest fits', () => {
  const { context, text } = fixture();
  const [, check, radio, area] = text.parentElement.children;
  check.href = 'data:text/plain,' + 'z'.repeat(900_000);
  area.value = 'y'.repeat(1_000_000);
  radio.labels = [{ innerText: 'n'.repeat(800_000) }];
  const observation = runNative(context);
  assert.ok(units(observation) <= answerLimit);
  assert.deepEqual(observation.elements.map(item => item.omitted ?? null),
    [null, null, null, ['value'], null, null, null, null]);
  assert.equal(observation.elements[0].href, null, 'no link still reads as none');
  assert.equal(observation.elements[7].value, 'locked', 'a short one after it stays');
});

test('the answer is filled to the last unit and never past it', () => {
  const { context, text } = fixture();
  text.value = 'v'.repeat(500);
  const whole = units(runNative(context));
  assert.equal(units(runNative(context, { answerLimit: whole })), whole);
  const short = runNative(context, { answerLimit: whole - 1 });
  assert.deepEqual(short.elements[0].omitted, ['value']);
  assert.ok(units(short) < whole);
});
