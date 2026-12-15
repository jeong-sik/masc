const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const code = fs.readFileSync(path.join(__dirname, "../radio/site/weather.js"), "utf8");

const url = station => "/voice/weather-" + String(station).padStart(64, "0") + ".mp3";
const now = Date.now() / 1000;
const cities = [
  { id: 108, name: "서울", lat: 37.57, lon: 126.97, celsius: 4.9, humidity: 66, audio: true },
  { id: 159, name: "부산", lat: 35.10, lon: 129.03, celsius: 7.3 },
  { id: 251, name: "고창군", lat: null, lon: null, celsius: 6.0 },
];
const catalog = { observed_at: now - 20, expires_at: now + 3600, readings: cities, regional_audio: true };
function onAir(id) {
  return {
    mode: "live", now,
    playing: {
      kind: "spot", channel: "main", id, text: "국내 실황", buffer_key: "national", audio_url: url(0),
      weather: { observed_at: catalog.observed_at, expires_at: catalog.expires_at, intro: "지역별 날씨",
        endings: Object.fromEntries(cities.map(city => [city.id, { audio_url: url(city.id), text: city.name }])) },
    },
  };
}

function listener(saved = "") {
  const requests = [];
  const values = new Map();
  const nodes = new Map();
  function getElementById(name) {
    if (!nodes.has(name)) nodes.set(name, {
      disabled: false, value: "", addEventListener(event, f) { this[event] = f; },
      replaceChildren() {}, add() {},
    });
    return nodes.get(name);
  }
  const listener = {
    addEventListener(event, cb) { this[event] = cb; },
    document: { getElementById },
    Option: class {},
    localStorage: { getItem: () => saved, setItem(k, v) { values.set(k, v); }, removeItem(k) { values.delete(k); } },
    navigator: { geolocation: { getCurrentPosition(ok, fail) { requests.push({ ok, fail }); } } },
    setTimeout() { return 1; }, clearTimeout() {},
  };
  listener.window = listener;
  vm.runInNewContext(code, listener);
  const { configure, tune } = listener.RadioWeather;
  configure(catalog);
  return {
    requests, values, configure, getElementById, events: listener,
    locate: () => getElementById("weather-locate").click(),
    pick(id) {
      const select = getElementById("weather-city");
      select.value = String(id);
      select.change();
    },
    air(id, edit = () => {}) {
      const snap = onAir(id);
      edit(snap);
      tune(snap);
      return snap.playing;
    },
  };
}

test("tuning in does not look up a location, and a denial keeps the national stream", () => {
  const page = listener();
  assert.equal(page.air(1).audio_url, url(0));
  assert.equal(page.requests.length, 0);
  page.locate();
  page.requests[0].fail();
  assert.equal(page.air(2).audio_url, url(0));
  assert.equal(page.values.size, 0);
});

test("one user action finds the closest reported station and stores only its code", () => {
  const page = listener();
  page.locate();
  page.requests[0].ok({ coords: { latitude: 37.58423, longitude: 126.994707 } });
  assert.deepEqual([...page.values.values()], ["108"]);
  const live = page.air(8);
  assert.equal(live.audio_url, url(108));
  assert.equal(live.text, "지역별 날씨 서울");
  assert.equal(page.events.RadioWeather.nationalFor(live).url, url(0));
  page.pick(159);
  assert.equal(page.air(8).audio_url, url(108));
  assert.equal(page.air(9).audio_url, url(159));
  page.pick("");
  assert.equal(page.air(10).audio_url, url(0));
  assert.equal(page.values.size, 0);
});

test("a newly rendered local ending never restarts a national bulletin", () => {
  const page = listener("159");
  const first = page.air(7, snap => { delete snap.playing.weather.endings["159"]; });
  assert.equal(first.audio_url, url(0));
  assert.equal(page.air(7).audio_url, url(0));
  assert.equal(page.air(8).audio_url, url(159));
});

test("more local voices for the same observations keep an ongoing location lookup", () => {
  const page = listener();
  page.locate();
  page.configure({ ...catalog, readings: cities.map(city => ({ ...city, audio: true })) });
  page.requests[0].ok({ coords: { latitude: 35.11, longitude: 129.02 } });
  assert.equal(page.air(8).audio_url, url(159));
});

test("manual choice and channel switch cancel late GPS answers", () => {
  const page = listener();
  page.locate();
  page.pick(251);
  page.requests[0].ok({ coords: { latitude: 35.11, longitude: 129.02 } });
  assert.equal(page.air("new").audio_url, url(251));
  page.locate();
  page.configure(null);
  page.configure(catalog);
  page.requests[1].ok({ coords: { latitude: 35.11, longitude: 129.02 } });
  assert.equal(page.air("other").audio_url, url(251));
});

test("overseas, unavailable, expired and off-air data cannot replace the national audio", () => {
  const visitor = listener();
  visitor.locate();
  visitor.requests[0].ok({ coords: { latitude: 38.72, longitude: -9.13 } });
  assert.equal(visitor.air(4).audio_url, url(0));
  const returning = listener("159");
  assert.equal(returning.air(5).audio_url, url(159));
  assert.equal(returning.requests.length, 0);
  for (const edit of [
    s => { delete s.playing.weather.endings["159"]; },
    s => { s.now = s.playing.weather.expires_at; },
    s => { s.playing.weather.endings["159"].audio_url = "https://example.org/voice.mp3"; },
    s => { s.playing.kind = "voice"; },
    s => { s.continuity = true; },
    s => { s.mode = "rehearsal"; },
  ]) assert.equal(returning.air(6, edit).audio_url, url(0));
});

test("preference withdrawal elsewhere cancels the pending lookup and resets the next broadcast", () => {
  for (const key of ["radio.weather.station.1", null]) {
    const page = listener("159");
    assert.equal(page.air(1).audio_url, url(159));
    page.locate();
    page.events.storage({ key, newValue: null });
    page.requests[0].ok({ coords: { latitude: 37.57, longitude: 126.97 } });
    assert.equal(page.air(1).audio_url, url(159));
    assert.equal(page.air(2).audio_url, url(0));
    assert.equal(page.values.size, 0);
  }
});

test("a corrected reading with the same timestamp replaces the old temperature and local coverage", () => {
  const page = listener("108");
  const earlier = page.getElementById("weather-observation").textContent;
  const revised = cities.map(row => ({ ...row, celsius: 2.2, audio: false }));
  page.configure({ ...catalog, readings: revised });
  assert.notEqual(page.getElementById("weather-observation").textContent, earlier);
  assert.ok(page.getElementById("weather-now").textContent.includes("2.2"));
});

test("a regional failure restores both the latest transcript and the national file for that segment", () => {
  const page = listener("108");
  const first = page.air(1);
  const next = page.air(1);
  const original = page.events.RadioWeather.nationalFor(first);
  assert.equal(original.restore(), true);
  assert.equal(next.text, "국내 실황");
  assert.equal(page.air(1).audio_url, url(0));
  assert.equal(page.air(2).audio_url, url(108));
  assert.equal(original.restore(), false);
  assert.equal(page.air(2).audio_url, url(108));
});
