const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const code = fs.readFileSync(path.join(__dirname, "../radio/site/nacre.js"), "utf8");

// A page just real enough to run the drawing code. Every canvas call is counted
// by name, and a number that is not finite fails where it is drawn.
function page() {
  const calls = new Map();
  const frames = [];
  const context = () => new Proxy({ globalAlpha: 1 }, {
    get(kept, name) {
      if (name in kept) return kept[name];
      return (...args) => {
        for (const value of args) if (typeof value === "number") assert.ok(Number.isFinite(value), `${String(name)} drew ${value}`);
        calls.set(name, (calls.get(name) || 0) + 1);
        return name === "createLinearGradient" ? { addColorStop() {} } : undefined;
      };
    },
    set(kept, name, value) {
      assert.ok(!/NaN|undefined/.test(String(value)), `${String(name)} is ${value}`);
      kept[name] = value;
      return true;
    },
  });
  const nodes = [];
  class Node {
    constructor(tag, width = 0, height = 0) {
      nodes.push(this);
      Object.assign(this, {
        tag, children: [], style: {}, attributes: {}, listeners: {}, textContent: "", className: "", title: "",
        hidden: false, disabled: false, clientWidth: width, clientHeight: height,
      });
      this.classList = { toggle: (name, on) => { this.classes = { ...this.classes, [name]: on }; } };
    }
    get firstChild() { return this.children[0]; }
    after(node) { this.nextElementSibling = node; }
    append(...nodes) { this.children.push(...nodes); }
    replaceChildren(...nodes) { this.children = nodes; }
    remove() { for (const parent of nodes) parent.children = parent.children.filter((node) => node !== this); }
    setAttribute(name, value) { this.attributes[name] = value; }
    addEventListener(name, fn) { this.listeners[name] = fn; }
    getContext() { return (this.context ??= context()); }
    getBoundingClientRect() { return { left: 0, top: 0, width: this.clientWidth || 130, height: this.clientHeight || 95 }; }
  }
  const document = { hidden: false, createElement: (tag) => new Node(tag), addEventListener() {} };
  const window = { devicePixelRatio: 1, matchMedia: () => ({ matches: false }) };
  const sandbox = {
    window, document, Math, Number, JSON, Map, Set, String, console,
    Path2D: class { constructor(d) { assert.ok(!/NaN|undefined|Infinity/.test(d), `path ${d}`); } },
    ResizeObserver: class { observe() {} },
    requestAnimationFrame: (fn) => frames.push(fn),
    cancelAnimationFrame: () => { frames.length = 0; },
  };
  vm.runInNewContext(code, sandbox);
  const parts = {
    hero: new Node("div", 1280, 800), scene: new Node("canvas", 1280, 800), tide: new Node("canvas", 1280, 112),
    box: new Node("div", 720, 500), note: new Node("p"),
    words: { host: "Host", guest: "Guest", speaking: "Speaking", waiting: "Waiting", onAir: "now", away: "not yet", empty: "empty", at: (s) => `${s.start_hour}h`, hours: (s) => `${s.start_hour}-${s.end_hour}` },
  };
  return {
    nacre: window.RadioNacre, parts, calls,
    draw() { calls.clear(); const due = frames.splice(0); for (const fn of due) fn(); return due.length; },
  };
}

const programme = (index, extra = {}) => ({
  title: `Programme ${index}`, credit: "Host", panelist_credits: [], concept: "", topic: "",
  start: index * 7200, start_hour: index * 2 % 24, end_hour: (index * 2 + 2) % 24, ...extra,
});
const day = (count) => Array.from({ length: count }, (_, i) => programme(i));
const plain = (value) => JSON.parse(JSON.stringify(value));

test("a name always draws the same face, and other names draw other faces", () => {
  const { nacre } = page();
  const names = ["Host", "Guest", "진행자", "손님", "뉴스", "작가", "감독"];
  for (const name of names) assert.deepEqual(plain(nacre.face(name, true)), plain(nacre.face(name, true)));
  assert.equal(new Set(names.map((name) => JSON.stringify(nacre.face(name, false)))).size, names.length);
});

test("a programme starting between 6 and 18 carries a sun, and others a moon", () => {
  const { nacre } = page();
  const day = (hour) => nacre.emblem({ title: "Same", start_hour: hour }).day;
  assert.deepEqual([0, 5, 6, 17, 18, 23].map(day), [false, false, true, true, false, false]);
});

test("every programme has one drawer, in the order of the day", () => {
  const { nacre } = page();
  for (const count of [0, 1, 7, 12, 13]) {
    // The station lists what is on air first, so its order starts anywhere in the day.
    const shows = day(count).map((_, i, all) => all[(i + 5) % count]);
    const places = plain(nacre.arrange(shows));
    assert.equal(places.length, Math.max(12, count));
    assert.equal(new Set(places.slice(0, 12).map((place) => place.area)).size, 12);
    const filled = places.filter((place) => place.show !== null).map((place) => shows[place.show]);
    assert.deepEqual(filled.map((show) => show.start_hour), shows.map((show) => show.start_hour).sort((a, b) => a - b));
    assert.equal(new Set(filled.map((show) => show.title)).size, count);
  }
});

test("only the programme on air says so, whichever drawer is opened", () => {
  const { nacre, parts } = page();
  const cabinet = nacre.create(parts);
  const said = () => drawers.flatMap((d, i) => (d.children[0].textContent === "now" || d.classes["is-live"] ? [i] : []));
  cabinet.show({ shows: day(12), now: 2, live: true, spoken: new Set() });
  const [door, ...drawers] = parts.box.children;
  for (const drawer of drawers) {
    drawer.onclick();
    assert.deepEqual(said(), [2]);
    assert.notEqual(door.children[0].textContent, "now");
  }
  for (const now of [2, -1]) {
    drawers[7].onclick();
    cabinet.show({ shows: day(12), now, live: false, spoken: new Set() });
    assert.deepEqual(said(), []);
    assert.ok([door, ...drawers].every((el) => !/now/.test(el.attributes["aria-label"])));
    assert.match(door.attributes["aria-label"], /^Programme 7,/, "losing the station leaves the opened programme open");
  }
});

test("a guest is dimmed until they speak, and an unlisted speaker joins", () => {
  const { nacre } = page();
  const show = programme(0, { panelist_credits: ["Early", "Late"] });
  const here = (spoken) => plain(nacre.cast(show, true, new Set(spoken))).map((p) => [p.name, p.host, p.here]);
  assert.deepEqual(here(["Host", "Early"]), [["Host", true, true], ["Early", false, true], ["Late", false, false]]);
  assert.deepEqual(here(["Host", "Visitor"]).at(-1), ["Visitor", false, true]);
  assert.ok(plain(nacre.cast(show, false, new Set(["Visitor"]))).every((p) => p.here && p.name !== "Visitor"));
});

test("the cabinet draws the programme on air and opens another one on a click", () => {
  const { nacre, parts, calls, draw } = page();
  const cabinet = nacre.create(parts);
  const shows = day(12);
  shows[3] = programme(3, { panelist_credits: ["Guest"], concept: "Stories" });
  shows[2] = programme(2, { panelist_credits: ["Late"] });
  cabinet.show({ shows, now: 2, live: true, spoken: new Set(["Host"]) });
  assert.equal(draw(), 1);
  assert.ok(calls.get("fill") > 100);
  const [door, ...drawers] = parts.box.children;
  assert.equal(parts.note.hidden, true);
  assert.equal(door.attributes["aria-label"], "Programme 2, 4-6, now, Host, Late (not yet)");
  assert.equal(drawers[3].attributes["aria-label"], "Programme 3, 6-8");

  drawers[3].onclick();
  assert.equal(draw(), 1);
  assert.equal(door.attributes["aria-label"], "Programme 3, 6-8, Host, Guest");
  assert.deepEqual(parts.box.nextElementSibling.children.map((tag) => tag.children[1].textContent), ["Host", "Guest"]);
  assert.equal(parts.note.hidden, false);
  assert.deepEqual(parts.note.children.map((row) => row.textContent), ["Programme 3", "6-8 · Stories"]);
  assert.deepEqual([drawers[2].classes, drawers[3].classes], [{ "is-live": true, "is-open": false }, { "is-live": false, "is-open": true }]);

  door.listeners.click();
  assert.equal(door.attributes["aria-label"], "Programme 2, 4-6, now, Host, Late (not yet)");
});

test("the current speaker follows the voice, not the last guest heard or an open drawer", () => {
  const { nacre, parts } = page();
  const cabinet = nacre.create(parts);
  const shows = [programme(0, { panelist_credits: ["First", "Later"] }), programme(1)];
  const spoken = new Set(["Host", "First", "Two", "Three", "Stand-in"]);
  const current = () => parts.box.nextElementSibling.children.filter(item => item.attributes["aria-current"] === "true")
    .map(item => item.children[1].textContent);
  const live = { shows, now: 0, live: true, spoken };
  cabinet.show({ ...live, speaker: "Stand-in" });
  assert.deepEqual(current(), ["Stand-in"]);
  assert.equal(parts.box.nextElementSibling.children.length, 6);
  assert.equal(parts.box.nextElementSibling.children[2].classes["is-away"], true);
  cabinet.show({ ...live, speaker: "Host" });
  assert.deepEqual(current(), ["Host"]);
  parts.box.children[2].onclick();
  assert.deepEqual(current(), []);
  parts.box.children[0].listeners.click();
  assert.deepEqual(current(), ["Host"]);
  cabinet.show(live);
  assert.deepEqual(current(), []);
  cabinet.show({ shows: [], now: -1, spoken: new Set(), live: false });
  assert.equal(parts.box.nextElementSibling.hidden, true);
  assert.equal(parts.box.nextElementSibling.children.length, 0);
});

test("the same answer from the station draws nothing, and the next programme opens the door", () => {
  const { nacre, parts, draw } = page();
  const cabinet = nacre.create(parts);
  const answer = (now, spoken) => ({ shows: day(12), now, live: true, spoken: new Set(spoken) });
  cabinet.show(answer(2, ["Host"]));
  draw();
  cabinet.show(answer(2, ["Host"]));
  assert.equal(draw(), 0);
  parts.box.children[6].onclick();
  draw();
  const opened = parts.box.children[0].attributes["aria-label"];
  cabinet.show(answer(2, ["Host", "Visitor"]));
  assert.equal(draw(), 1);
  assert.equal(parts.box.children[0].attributes["aria-label"], opened);
  cabinet.show(answer(3, []));
  assert.equal(opened, "Programme 5, 10-12, Host");
  assert.equal(parts.box.children[0].attributes["aria-label"], "Programme 3, 6-8, now, Host (not yet)");
});

test("a channel with one programme or none keeps the empty drawers shut", () => {
  const { nacre, parts, draw } = page();
  const cabinet = nacre.create(parts);
  cabinet.show({ shows: day(1), now: 0, live: false, spoken: new Set() });
  draw();
  const [first, ...rest] = parts.box.children.slice(1);
  assert.equal(first.children[0].textContent, "0h");
  assert.ok(rest.every((d) => d.disabled && d.onclick === null && d.attributes["aria-label"] === "empty"));
  cabinet.show({ shows: [], now: -1, live: false, spoken: new Set() });
  draw();
  assert.equal(parts.box.hidden, true);
  assert.equal(parts.note.hidden, true);
});

test("a list picture is drawn once and copied for every row", () => {
  const { nacre, calls } = page();
  for (const [kind, subject] of [["face", "Host"], ["programme", programme(3)], ["song", "A song"]]) {
    calls.clear();
    const first = nacre.stamp(kind, subject);
    assert.ok(calls.get("fill") > 10, kind);
    calls.clear();
    assert.notEqual(nacre.stamp(kind, subject), first);
    assert.deepEqual([...calls], [["drawImage", 1]], kind);
  }
});

test("the waves fill with the song and are not redrawn for less than half a scale", () => {
  const { nacre, parts, calls } = page();
  const cabinet = nacre.create(parts);
  const drew = (fraction) => { calls.clear(); cabinet.progress(fraction); return (calls.get("fill") || 0) > 0; };
  assert.deepEqual([0, 0.001, 0.5, 0.501, 1, 7].map(drew), [true, false, true, false, true, false]);
});
