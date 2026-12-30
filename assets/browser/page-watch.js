// What a workflow asks the page about itself: what is moving on it, and what
// took a click. The page is its document, the open shadow roots in it and the
// documents of its same-origin frames. A frame from another origin is one box.
const args = arguments[0], key = Symbol.for('masc.browser.watch');
const kept = window[key] ??= {motion: null, click: null};
// A script of the page may have given these names to something of its own.
const {performance, MutationObserver, setTimeout, clearTimeout} = window;
// How a receipt names an element: what it is, then the words on it. What a
// person typed into it is not among them.
const nameLength = 60;
const named = node => {
  const element = node.nodeType === node.ELEMENT_NODE ? node
    : node.host ?? node.parentElement ?? node.defaultView?.frameElement;
  if (!element) return 'the page';
  const clean = text => (text ?? '').replace(/\s+/g, ' ').trim();
  const attribute = name => clean(element.getAttribute(name));
  const labelledBy = attribute('aria-labelledby').split(' ').filter(Boolean)
    .map(id => clean(element.ownerDocument.getElementById(id)?.textContent)).join(' ');
  const pushed = element.localName === 'input' && ['submit', 'button', 'reset'].includes(element.type);
  const filled = element.isContentEditable || ['input', 'textarea', 'select'].includes(element.localName)
    || element.querySelector('[contenteditable]') !== null;
  const words = Array.from(attribute('aria-label') || labelledBy || clean(element.labels?.[0]?.innerText)
    || attribute('alt') || attribute('title') || attribute('placeholder')
    || (pushed ? clean(element.value) : filled ? '' : clean(element.innerText)));
  // A form's own id property is the field that is called id, when it has one.
  const kind = attribute('role') || element.localName, id = attribute('id');
  if (words.length === 0) return id ? kind + '#' + id : kind;
  return kind + ' "' + words.slice(0, nameLength).join('') + (words.length > nameLength ? '…' : '') + '"';
};
const eachRoot = (root, see) => {
  see(root);
  for (const element of root.querySelectorAll('*')) {
    if (element.shadowRoot) eachRoot(element.shadowRoot, see);
    if (element.contentDocument) eachRoot(element.contentDocument, see);
  }
};
// Where the viewport of a frame begins in the viewport around it.
const cornerOf = frame => {
  const box = frame.getBoundingClientRect();
  return {x: box.left + frame.clientLeft, y: box.top + frame.clientTop};
};

if (args.ask === 'motion') {
  // One observer stays on the page from a wait's first look to its last. A wait
  // that ends while the page cannot be asked has no last look, so an observer
  // that nobody asks for this long goes by itself.
  const lapseMs = 10_000;
  if (args.first) kept.motion?.stop();
  if (kept.motion === null) {
    const roots = new Set();
    const moved = (node, how) => { motion.at = performance.now(); motion.node = node; motion.how = how; };
    const observer = new MutationObserver(records => moved(records[records.length - 1].target, 'changed'));
    const scrolled = event => moved(event.target, 'scrolled');
    const motion = kept.motion = {at: 0, node: null, how: '', lapse: undefined,
      follow(root) {
        if (roots.has(root)) return;
        roots.add(root);
        observer.observe(root, {subtree: true, childList: true, attributes: true, characterData: true});
        root.addEventListener('scroll', scrolled, true);
        moved(root, 'appeared');
      },
      stop() {
        clearTimeout(motion.lapse);
        observer.disconnect();
        for (const root of roots) root.removeEventListener('scroll', scrolled, true);
        kept.motion = null;
      }};
  }
  const motion = kept.motion, loading = [], animating = [];
  clearTimeout(motion.lapse);
  motion.lapse = setTimeout(motion.stop, lapseMs);
  eachRoot(document, root => {
    motion.follow(root);
    if (root.nodeType === root.DOCUMENT_NODE && root.readyState !== 'complete') loading.push(root);
    // An animation without an end, such as a spinner, moves whether or not
    // anything is coming, so it does not hold the wait.
    for (const {playState, effect} of root.getAnimations())
      if (playState === 'running' && effect?.target && Number.isFinite(effect.getComputedTiming().endTime))
        animating.push(effect.target);
  });
  const sentence = (nodes, how) => nodes.length === 0 ? []
    : [named(nodes[0]) + ' is ' + how + (nodes.length > 1 ? ', and ' + (nodes.length - 1) + ' more' : '')];
  const idle = performance.now() - motion.at;
  const moving = [...sentence(loading, 'loading'), ...sentence(animating, 'animating'),
    ...(idle < args.windowMs ? [named(motion.node) + ' ' + motion.how + ' ' + Math.round(idle) + ' ms ago'] : [])];
  if (args.last || (args.alone && moving.length === 0)) motion.stop();
  return moving;
}

if (args.ask === 'aim') {
  // A click at a point has its place before the press. What a selector finds
  // is known to the SDK alone.
  const viewport = args.x === undefined ? null : browserScene({mode: 'viewport'});
  if (args.viewport !== undefined) {
    const moved = Object.keys(viewport).filter(part => viewport[part] !== args.viewport[part]);
    if (moved.length > 0) return {moved: 'nothing was pressed: ' + (moved.includes('documentId')
      ? 'the document was replaced after that viewport was read'
      : moved.map(part => part + ' was ' + args.viewport[part] + ' and is now ' + viewport[part]).join(', '))
      + '; take a new screenshot'};
  }
  kept.click?.stop();
  // A click on the words of a button is a click on the button.
  const controls = 'a[href],button,input,select,textarea,summary,label,[contenteditable=true],[onclick]';
  const actionRoles = new Set('button link checkbox radio switch menuitem menuitemcheckbox menuitemradio tab option combobox'.split(' '));
  const control = target => {
    for (let node = target; node; node = node.parentElement ?? node.getRootNode().host)
      if (node.matches(controls) || actionRoles.has(node.getAttribute('role'))) return node;
    return target;
  };
  let under = null;
  if (viewport !== null) {
    let {x, y} = args, root = document;
    while (root) {
      let hit = root.elementFromPoint(x, y);
      while (hit?.shadowRoot) {
        const inner = hit.shadowRoot.elementFromPoint(x, y);
        if (inner === null || inner === hit) break;
        hit = inner;
      }
      if (hit === null) break;
      under = hit;
      root = hit.contentDocument;
      if (root) {
        const corner = cornerOf(hit);
        x -= corner.x; y -= corner.y;
      }
    }
  }
  // The events of a frame stay in its own window, so every window listens.
  const views = [], events = ['pointerdown', 'click', 'auxclick'];
  eachRoot(document, root => { if (root.nodeType === root.DOCUMENT_NODE) views.push(root.defaultView); });
  // Not by an AbortSignal: a zone.js older than 0.14.3 does not know it, and
  // would leave the page deaf to the clicks that it listens for afterwards.
  const click = kept.click = {pressed: null, clicked: null, stop() {
    for (const view of views) {
      // A frame that went to another origin took its listeners with it, and its
      // window throws at every question.
      try { for (const type of events) view.removeEventListener(type, took, true); } catch {}
    }
  }};
  // Written down while the event passes: a handler may rename its button,
  // remove it or scroll it away.
  function took(event) {
    if (!event.isTrusted) return;
    const part = event.type === 'pointerdown' ? 'pressed' : 'clicked';
    let x = event.clientX, y = event.clientY;
    for (let view = event.currentTarget; view !== window; view = view.parent) {
      const corner = cornerOf(view.frameElement);
      x += corner.x; y += corner.y;
    }
    click[part] ??= {element: named(control(event.composedPath()[0])),
      x: Math.round(x), y: Math.round(y), viewport: browserScene({mode: 'viewport'})};
    if (part === 'clicked') click.stop();
  }
  for (const view of views) for (const type of events) view.addEventListener(type, took, true);
  return {point: viewport === null ? null
    : {...(under === null ? {} : {element: named(control(under))}), x: args.x, y: args.y, viewport}};
}

if (args.ask === 'landed') {
  const click = kept.click;
  // A document that was not there at the press has nothing to say of it.
  if (click === null) return null;
  click.stop();
  kept.click = null;
  return {pressed: click.pressed, clicked: click.clicked};
}
throw new Error('unknown_page_question');
