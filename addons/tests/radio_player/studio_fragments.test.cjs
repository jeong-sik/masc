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

test("native live playback remains usable even when the browser claims to handle multiplexed MP4", async () => {
  const { receive } = await studio;
  const previous = global.window;
  let opened = 0;
  global.window = { MediaSource: { isTypeSupported() { opened++; return true; } } };
  try {
    for (const name of ["tv", "radio"]) {
      const player = { canPlayType: type => type === "application/vnd.apple.mpegurl" ? "maybe" : "" };
      await receive(player, "/studio/output/test/", name, new AbortController().signal);
      assert.equal(player.src, "/studio/output/test/" + name + ".m3u8");
    }
    assert.equal(opened, 0);
    global.window = {};
    const unsupported = { canPlayType: () => "" };
    await assert.rejects(receive(unsupported, "/studio/output/test/", "tv", new AbortController().signal));
    assert.equal(unsupported.src, undefined);
  } finally {
    if (previous === undefined) delete global.window;
    else global.window = previous;
  }
});
