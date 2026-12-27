const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const code = fs.readFileSync(path.join(__dirname, "../radio/site/notes.js"), "utf8");

const full = {
  title: "Sunny Afternoon", performer: "The Kinks", cover: "/notes/pictures/c",
  story: { speaker: "Host", text: "The taxman took it all." },
  artist: {
    name: "Kinks",
    about: { text: "A band.", source: "https://wiki/Kinks", licence: "CC", photo: { url: "/notes/pictures/p", source: "https://commons/p", credit: "Someone · CC" } },
    albums: [{ year: 1964, title: "Kinks" }, { year: 1965, title: "Kinda Kinks" }],
  },
  plays: { count: 6, recent: [{ title: "Lola", started_at: 5 }] },
};
const bare = { title: "Quiet Song", performer: "Nobody", cover: null, story: null, artist: null, plays: { count: 0, recent: [] } };

function page(answers) {
  class Node {
    constructor(tag) { Object.assign(this, { tag, children: [], listeners: {}, textContent: "", className: "", hidden: true, open: false }); }
    append(...nodes) { this.children.push(...nodes); }
    replaceChildren(...nodes) { this.children = nodes; }
    addEventListener(name, fn) { this.listeners[name] = fn; }
    get text() { return this.textContent + this.children.map((node) => node.text ?? node).join(" "); }
  }
  const named = (tag, values) => Object.assign(new Node(tag), values);
  const parts = Object.fromEntries(["box", "cover", "title", "performer", "pages"].map((id) => [id, new Node(id)]));
  const asked = [];
  const timers = [];
  const window = {};
  vm.runInNewContext(code, {
    window, document: { createElement: (tag) => new Node(tag) }, Map, String, Boolean,
    setTimeout: (fn) => timers.push(fn), clearTimeout: (id) => { if (id) timers[id - 1] = null; },
  });
  const notes = window.RadioNotes.create({
    parts,
    words: {
      story: "Story", source: "Wikipedia", shortened: (licence) => `shortened, ${licence}`,
      albums: (count) => `${count} albums`, plays: (count) => `${count} plays`, day: (at) => `day ${at}`,
    },
    fetchJson: async (url) => {
      asked.push(url);
      const answer = answers[url.split("/").at(-1)];
      if (!answer) throw new Error("down");
      return typeof answer === "function" ? answer() : answer;
    },
    picture: (url, subject, kind) => (url || kind ? named("img", { src: url, subject }) : null),
    link: (href, text) => named("a", { href, textContent: text }),
  });
  const settle = () => new Promise((done) => setImmediate(done));
  return {
    notes, parts, asked, timers, settle,
    show: async (id) => { notes.show(id); await settle(); },
    opened: () => parts.pages.children.map((one) => [one.children[0].textContent, one.open]),
  };
}

test("a song opens its story and artist, with albums and plays folded", async () => {
  const { parts, opened, show, asked, timers } = page({ a: full });
  await show("a");
  await show("a");
  assert.deepEqual(asked, ["/notes/a"]);
  assert.equal(timers.length, 0);
  assert.equal(parts.box.hidden, false);
  assert.deepEqual([parts.title.textContent, parts.performer.textContent], ["Sunny Afternoon", "The Kinks"]);
  assert.equal(parts.cover.children[0].src, "/notes/pictures/c");
  assert.deepEqual(opened(), [["Story", true], ["Kinks", true], ["2 albums", false], ["6 plays", false]]);
  const [, artist, albums, plays] = parts.pages.children;
  const [, figure, , source] = artist.children;
  assert.deepEqual([figure.children[0].src, figure.children[1].children[0].href, figure.children[1].text],
    ["/notes/pictures/p", "https://commons/p", "Someone · CC"]);
  assert.equal(source.children[0].href, "https://wiki/Kinks");
  assert.match(source.text, /shortened, CC/);
  assert.equal(albums.children[1].children.length, 2);
  assert.match(plays.text, /day 5 Lola/);
});

test("a page a listener folds stays folded for the next song", async () => {
  const { parts, opened, show } = page({ a: full, b: full });
  await show("a");
  const [story, , albums] = parts.pages.children;
  Object.assign(story, { open: false }).listeners.toggle();
  Object.assign(albums, { open: true }).listeners.toggle();
  await show("b");
  assert.deepEqual(opened().map(([, open]) => open), [false, true, true, false]);
});

test("a song with only its plays opens them, and the next song with a story folds them again", async () => {
  const { parts, opened, show } = page({ a: { ...bare, plays: full.plays }, b: full, c: full });
  await show("a");
  assert.deepEqual(opened(), [["6 plays", true]]);
  // The browser reports the page this section opened as a toggle as well.
  parts.pages.children[0].listeners.toggle();
  await show("b");
  assert.deepEqual(opened().map(([, open]) => open), [true, true, false, false]);
  const plays = parts.pages.children[3];
  Object.assign(plays, { open: true }).listeners.toggle();
  Object.assign(plays, { open: false }).listeners.toggle();
  Object.assign(plays, { open: true }).listeners.toggle();
  await show("c");
  assert.deepEqual(opened().map(([, open]) => open), [true, true, false, true]);
});

test("a list opened for want of a story stays open when the artist arrives", async () => {
  const answers = { a: { ...bare, plays: full.plays }, b: full };
  const { opened, show, timers, settle } = page(answers);
  await show("a");
  assert.deepEqual(opened(), [["6 plays", true]]);
  answers.a = { ...full, story: null };
  timers[0]();
  await settle();
  assert.deepEqual(opened(), [["Kinks", true], ["2 albums", false], ["6 plays", true]]);
  await show("b");
  assert.deepEqual(opened().map(([, open]) => open), [true, true, false, false]);
});

test("a song with nothing to read shows no section, and the last song's does not stay", async () => {
  const { parts, show } = page({ a: full, b: bare });
  for (const next of ["b", "missing"]) {
    await show("a");
    assert.equal(parts.box.hidden, false);
    await show(next);
    assert.equal(parts.box.hidden, true);
  }
  await show("a");
  await show(null);
  assert.equal(parts.box.hidden, true);
});

test("an artist still being looked up is asked for once more, unless the song changed", async () => {
  const answers = { a: { ...full, artist: null }, b: full };
  const { opened, show, asked, timers, settle } = page(answers);
  await show("a");
  assert.equal(opened().length, 2);
  answers.a = full;
  timers[0]();
  await settle();
  assert.equal(opened().length, 4);
  assert.deepEqual([asked, timers.length], [["/notes/a", "/notes/a"], 1]);

  answers.a = { ...full, artist: null };
  await show("b");
  await show("a");
  await show("b");
  assert.equal(timers.at(-1), null);
});

test("a second read that fails leaves the story on the page", async () => {
  const answers = { a: { ...full, artist: null } };
  const { parts, opened, show, timers, settle } = page(answers);
  await show("a");
  delete answers.a;
  timers[0]();
  await settle();
  assert.equal(parts.box.hidden, false);
  assert.deepEqual(opened().map(([heading]) => heading), ["Story", "6 plays"]);
});

test("an answer that arrives after the song changed is dropped", async () => {
  let answer;
  const { parts, notes, show, settle } = page({ slow: () => new Promise((done) => { answer = done; }), b: bare });
  notes.show("slow");
  await settle();
  await show("b");
  answer(full);
  await settle();
  assert.equal(parts.title.textContent, "Quiet Song");
  assert.equal(parts.box.hidden, true);
});
