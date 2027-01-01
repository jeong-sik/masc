// The receiver consumes the studio's own six-segment, fragmented MP4 output.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const studio = import("../../radio/site/studio_fragments.mjs");

function live(start, count, name = "tv") {
  const items = Array.from({ length: count }, (_, i) => "#EXTINF:2.000000,\n" +
    name + "-" + String(start + i).padStart(9, "0") + ".m4s\n");
  return "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:" + start +
    '\n#EXT-X-MAP:URI="init_' + name + '.mp4"\n' + items.join("");
}

test("the return joins near the live edge then consumes every new fragment once", async () => {
  const { fragments } = await studio;
  const a = fragments(live(0, 1), "tv");
  assert.deepEqual(a.files, ["tv-000000000.m4s"]);
  assert.equal(a.seconds, 2);
  const b = fragments(live(90, 6), "tv");
  assert.deepEqual(b.files, ["tv-000000093.m4s", "tv-000000094.m4s", "tv-000000095.m4s"]);
  assert.deepEqual(fragments(live(90, 6), "tv", b.next).files, []);
  const c = fragments(live(92, 6), "tv", b.next);
  assert.deepEqual(c.files, ["tv-000000096.m4s", "tv-000000097.m4s"]);
  assert.deepEqual(fragments(live(3, 1, "radio"), "radio").files, ["radio-000000003.m4s"]);
  assert.throws(() => fragments(live(99, 6), "tv", c.next));
  assert.throws(() => fragments(live(0, 6), "tv", c.next));
});

test("a return can only use the current station's paired outputs and ordered segments", async () => {
  const { fragments, returnPath } = await studio;
  const base = "/studio/output/my-station/" + "a".repeat(32) + "/";
  const pair = { tv: base + "tv.m3u8", radio: base + "radio.m3u8" };
  assert.equal(returnPath(pair), base);
  assert.equal(returnPath(null), null);
  assert.equal(returnPath({ ...pair, radio: pair.radio.replace("my-station", "next") }), null);
  assert.equal(returnPath({ ...pair, radio: pair.radio.replace("a".repeat(32), "b".repeat(32)) }), null);
  for (const prefix of ["//other.invalid", "/other", "https://other.invalid"]) {
    assert.equal(returnPath({ tv: prefix + pair.tv, radio: prefix + pair.radio }), null);
  }
  const regular = live(3, 4);
  for (const altered of [
    regular.replace("init_tv", "init_radio"),
    regular.replace("tv-000000003", "radio-000000003"),
    regular.replace("tv-000000004", "../tv-000000004"),
    regular.replace("tv-000000005", "https://other.invalid/file"),
    regular.replace("tv-000000005", "tv-000000006"),
    regular + "#EXT-X-ENDLIST\n", regular + "#EXT-X-DISCONTINUITY\n",
  ]) assert.throws(() => fragments(altered, "tv"));
});

test("live media has a single timeline, one map, and one duration per complete file", async () => {
  const { fragments } = await studio;
  const regular = live(3, 2);
  const tag = "#EXTINF:2.000000,";
  const dated = regular.replace(tag, "#EXTINF:1.984000,\n#EXT-X-PROGRAM-DATE-TIME:2026-12-31T00:00:00.000Z");
  assert.deepEqual(fragments(dated.replaceAll("\n", "\r\n"), "tv", 4),
    { files: ["tv-000000004.m4s"], seconds: 2, next: 5 });
  for (const invalid of [
    "#EXT-X-MEDIA-SEQUENCE:3", "#EXT-X-MEDIA-SEQUENCE:99", "#EXT-X-TARGETDURATION:1",
    '#EXT-X-MAP:URI="init_tv.mp4"', '#EXT-X-MAP:URI="init_radio.mp4"',
    "#EXT-X-GAP", "#EXT-X-BYTERANGE:16", "#EXT-X-KEY:METHOD=NONE", tag,
  ]) assert.throws(() => fragments(regular.replace(tag, invalid + "\n" + tag), "tv"), /playlist/);
  for (const invalid of [
    regular.replace(tag, ""), regular.replace(tag, "#EXTINF:0,"),
    regular.replace(tag, "#EXTINF:2.5,"), regular + tag,
    regular.replace("SEQUENCE:3", "SEQUENCE:+3"),
    regular.replace("#EXT-X-TARGETDURATION:2\n", "") + "#EXT-X-TARGETDURATION:2\n",
    live(Number.MAX_SAFE_INTEGER, 1),
  ]) assert.throws(() => fragments(invalid, "tv"), /playlist/);
  for (const next of [3.5, NaN, "4"]) assert.throws(() => fragments(regular, "tv", next), /window/);
});

test("the indicated buffer ends at the first gap and drops belong to this player", async () => {
  const { playbackStats } = await studio;
  const media = {
    buffered: { length: 2, start: i => [11, 20][i], end: i => [14, 24][i] },
    currentTime: 12.25,
  };
  assert.deepEqual(playbackStats(media), { seconds: 1.75, frames: null });
  media.currentTime = 14;
  assert.equal(playbackStats(media).seconds, 0);
  media.currentTime = 23;
  media.getVideoPlaybackQuality = () => ({ totalVideoFrames: 0, droppedVideoFrames: 0 });
  assert.equal(playbackStats(media).frames, null);
  media.getVideoPlaybackQuality = () => ({ totalVideoFrames: 746, droppedVideoFrames: 18 });
  assert.deepEqual(playbackStats(media), { seconds: 1, frames: { total: 746, dropped: 18 } });
});

test("advertised HLS gets one MSE fallback until it has played a while, never later or after cancellation", async t => {
  const { receive } = await studio;
  const previous = global.window;
  const urls = [];
  class Source extends EventTarget {
    static isTypeSupported() { return true; }
  }
  global.window = { MediaSource: Source };
  t.after(() => {
    if (previous === undefined) delete global.window;
    else global.window = previous;
  });
  t.mock.method(URL, "createObjectURL", () => "blob:test");
  t.mock.method(URL, "revokeObjectURL", url => urls.push(url));

  function listen(name, rejection) {
    const controller = new AbortController();
    const media = Object.assign(new EventTarget(), {
      seconds: 0,
      played: { get length() { return media.seconds ? 1 : 0; }, start: () => 40, end: () => 40 + media.seconds },
      attempts: [],
      canPlayType: type => type === "application/vnd.apple.mpegurl" ? "maybe" : "",
      play() {
        this.attempts.push(this.src);
        if (this.attempts.length === 1 && rejection) return Promise.reject({ name: rejection });
        return Promise.resolve();
      },
      errorEvent(code) {
        this.error = { code };
        this.dispatchEvent(new Event("error"));
      },
      close() { controller.abort(); },
    });
    receive(media, "/studio/output/test/", name, controller.signal, () => {
      if (!controller.signal.aborted) media.failed = true;
      controller.abort();
    });
    return media;
  }

  for (const name of ["tv", "radio"]) {
    const url = "/studio/output/test/" + name + ".m3u8";
    const player = listen(name, "NotSupportedError");
    assert.deepEqual(player.attempts, [url]);
    player.errorEvent(3);
    await Promise.resolve(); // late rejection of the first play()
    assert.deepEqual(player.attempts, [url, "blob:test"]);
    assert(!player.failed);
    player.errorEvent(3);
    assert(player.failed);
    assert.equal(player.attempts.length, 2);

    // Chromium played 0.035 s of a one-segment playlist before its parser failed.
    const brief = listen(name);
    brief.seconds = 0.035;
    brief.errorEvent(4);
    assert(!brief.failed);
    assert.deepEqual(brief.attempts, [url, "blob:test"]);
    brief.errorEvent(4);
    assert(brief.failed);
    assert.equal(brief.attempts.length, 2);

    const running = listen(name);
    running.seconds = 3;
    running.errorEvent(2);
    assert(running.failed);
    assert.deepEqual(running.attempts, [url]);
  }
  const cancelled = listen("tv", "NotSupportedError");
  cancelled.close();
  cancelled.errorEvent(3);
  const denied = listen("radio", "NotAllowedError");
  const stopped = listen("tv");
  stopped.errorEvent(1);
  await Promise.resolve();
  assert.deepEqual(urls, Array(4).fill("blob:test"));
  assert(!cancelled.failed);
  assert(denied.failed && stopped.failed);
  for (const player of [cancelled, denied, stopped]) assert.equal(player.attempts.length, 1);

  global.window = {};
  const unsupported = listen("tv", "NotSupportedError");
  await Promise.resolve();
  assert(unsupported.failed);
  assert.equal(unsupported.attempts.length, 1);
});
