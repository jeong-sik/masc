// An ego Page over a small page of its own, for the workflow steps that look at
// the page and press on it. It runs ahead of the production step script. The
// clock moves only while the script waits, so no case takes real time. The page
// is as much DOM as scene.js and page-watch.js read; what a real browser does
// with them is not shown here.
import vm from 'node:vm';
import {writeFileSync} from 'node:fs';

const clock = {now: 0, due: []};
const later = (ms, run) => { const item = {at: clock.now + ms, run}; clock.due.push(item); return item; };
const pass = ms => {
  const end = clock.now + ms;
  for (;;) {
    const next = clock.due.filter(item => item.at <= end).sort((a, b) => a.at - b.at)[0];
    if (next === undefined) break;
    clock.due.splice(clock.due.indexOf(next), 1);
    clock.now = next.at;
    next.run();
  }
  clock.now = end;
};
const epoch = 1_794_000_000_000;
Date.now = () => epoch + clock.now;
Object.defineProperty(globalThis, 'performance', {value: {now: () => clock.now}});

class Heard {
  listeners = [];
  addEventListener(type, run) { this.listeners.push({type, run}); }
  removeEventListener(type, run) { this.listeners = this.listeners.filter(one => one.type !== type || one.run !== run); }
  hear(event) { for (const {type, run} of this.listeners) if (type === event.type) run({...event, currentTarget: this}); }
}
class Element {
  nodeType = 1;
  ELEMENT_NODE = 1;
  parentElement = null;
  // box is [left, top, width, height] in the viewport. hold runs when the
  // button goes down on the element, press when it is clicked.
  constructor(localName, {text = '', box = [0, 0, 0, 0], hold = () => {}, press = () => {}, ...attributes} = {}, children = []) {
    Object.assign(this, {localName, text, box, hold, press, attributes, children});
    for (const child of children) child.parentElement = this;
  }
  get id() { return this.attributes.id ?? ''; }
  get innerText() { return [this.text, ...this.children.map(child => child.innerText)].filter(Boolean).join(' '); }
  getAttribute(name) { return this.attributes[name] ?? null; }
  getRootNode() { return tab.document; }
  matches(selectors) {
    return selectors.split(',').some(selector => {
      const [, name, attribute, value] = /^(\w*)(?:\[(\w+)(?:=(\w+))?\])?$/.exec(selector);
      return (name === '' || name === this.localName)
        && (attribute === undefined || (value === undefined ? attribute in this.attributes : this.attributes[attribute] === value));
    });
  }
  get inside() { return this.children.flatMap(child => [child, ...child.inside]); }
  querySelector(selectors) { return this.inside.find(one => one.matches(selectors)) ?? null; }
  // A border of one pixel, for a frame's own viewport to begin inside of.
  clientLeft = 1;
  clientTop = 1;
  getBoundingClientRect() { const [left, top, width, height] = this.box; return {left, top, width, height}; }
}

// What the case sees of the run once the process ends.
const seen = {pressed: [], askedOnTheWay: 0};
process.on('exit', () => console.log('seen ' + JSON.stringify({...seen,
  listening: [tab.window, tab.document].flatMap(one => one.listeners).map(one => one.type)})));

const events = [];
let requests = 0, documents = 0, onTheWay = false, observers = [], page, tab;
// A request that is answered after `answered` ms, or never. The answer runs
// `then`, and its end is told at once unless `ends` is false.
const send = ({url, type = 'Fetch', frame = 'T1', answered, loader = tab.loader, then = () => {}, ends = true}) => {
  const requestId = 'R' + ++requests;
  events.push({method: 'Network.requestWillBeSent', params: {requestId, type, frameId: frame, loaderId: loader,
    wallTime: Date.now() / 1000, request: {url, method: 'GET', headers: {}}}});
  if (answered === undefined) return;
  later(answered, () => {
    events.push({method: 'Network.responseReceived', params: {requestId, response: {status: 200, mimeType: '', headers: {}}}});
    then();
    if (ends) events.push({method: 'Network.loadingFinished', params: {requestId, encodedDataLength: 1}});
  });
};
// Changes a node the way a script on the page would.
const change = (node, edit) => { edit(node); for (const observer of observers) observer.run([{target: node}]); };
const append = (parent, child) => change(parent, node => { child.parentElement = node; node.children.push(child); });
const documentOf = body => Object.assign(new Heard(), {nodeType: 9, ELEMENT_NODE: 1, DOCUMENT_NODE: 9,
  readyState: 'complete', title: 'Slack', body,
  documentElement: {}, animations: [],
  getAnimations() { return this.animations; },
  querySelectorAll: () => [body, ...body.inside],
  elementFromPoint: (x, y) => [body, ...body.inside].findLast(({box: [left, top, width, height]}) =>
    x >= left && x < left + width && y >= top && y < top + height) ?? null});
// Puts a document of the same origin into a frame of the page.
const fillFrame = (frame, body) => {
  const document = documentOf(body);
  document.defaultView = Object.assign(new Heard(), {document, frameElement: frame, parent: tab.window});
  frame.contentDocument = document;
};
const show = (url, body) => {
  observers = [];
  const number = ++documents;
  const document = documentOf(body);
  const window = Object.assign(new Heard(), {document, location: {href: url}, performance: {now: () => clock.now},
    innerWidth: 800, innerHeight: 600, scrollX: 0, scrollY: 0, devicePixelRatio: 2,
    setTimeout: (run, ms) => later(ms, run),
    clearTimeout: item => { clock.due = clock.due.filter(one => one !== item); },
    // The document's ID is its number in every byte.
    crypto: {getRandomValues: array => array.fill(number)},
    MutationObserver: class {
      constructor(run) { this.run = run; }
      observe() { observers.push(this); }
      disconnect() { observers = observers.filter(one => one !== this); }
    }});
  window.window = window;
  const context = vm.createContext(window);
  const pageWindow = vm.runInContext('window', context);
  document.defaultView = pageWindow;
  tab = {window: pageWindow, document, body, loader: 'L' + number, context};
};
// A document that arrives after `answered` ms and takes the place of this one.
const leave = (url, answered, body) => {
  onTheWay = true;
  const loader = 'L' + (documents + 1);
  send({url, type: 'Document', answered, loader, then() {
    onTheWay = false;
    show(url, body);
    events.push({method: 'Page.frameNavigated', params: {frame: {id: 'T1', loaderId: loader}}});
  }});
};

page = {
  label: 'p1', targetId: 'T1', openedBy: 'agent', spaceId: 51,
  url: async () => tab.window.location.href,
  title: async () => tab.document.title,
  info: async () => ({url: tab.window.location.href}),
  snapshot: async () => tab.body.innerText,
  events: async () => events.splice(0),
  waitForEvent: () => new Promise(() => {}),
  waitForTimeout: async ms => { pass(ms); },
  async evaluate(expression) {
    // The SDK holds the question until the document arrives, and stops that
    // document when it takes too long.
    if (onTheWay) {
      seen.askedOnTheWay++;
      for (let held = 0; onTheWay && held < 15000; held += 100) pass(100);
      if (onTheWay) throw new Error('the page was asked while a new document was on its way');
    }
    return JSON.parse(JSON.stringify(vm.runInContext(expression, tab.context)));
  },
  // The picture is a PNG signature and the words that were on the page then.
  async screenshot({path, clip = null}) {
    writeFileSync(path, Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
      Buffer.from(JSON.stringify({clip, text: tab.body.innerText}))]));
    return path;
  },
  mouse: {async click(x, y) {
    seen.pressed.push([x, y]);
    let view = tab.window, target = view.document.elementFromPoint(x, y);
    while (target.contentDocument) {
      x -= target.box[0] + target.clientLeft; y -= target.box[1] + target.clientTop;
      view = target.contentDocument.defaultView;
      target = view.document.elementFromPoint(x, y);
    }
    // The events of a frame from another origin stay in that frame.
    if (target.localName === 'iframe') return {};
    const event = type => ({type, isTrusted: true, clientX: x, clientY: y, composedPath: () => [target]});
    view.hear(event('pointerdown'));
    target.hold();
    // What went away while the button was down gets no click.
    if (view.document.elementFromPoint(x, y) !== target) return {};
    view.hear(event('click'));
    for (let node = target; node !== null; node = node.parentElement) node.press();
    return {};
  }},
  // Presses the middle of the element whose id the selector gives.
  async click(selector) {
    const [left, top, width, height] = [tab.body, ...tab.body.inside].find(one => '#' + one.id === selector).box;
    return page.mouse.click(left + width / 2, top + height / 2);
  },
};
const taskSpace = async () => ({
  spaceId: 51, ownership: 'agent', page: () => page,
  tabs: async () => [{label: 'p1', targetId: 'T1', openedBy: 'agent', page, url: await page.url(), title: 'Slack', active: true}],
});
