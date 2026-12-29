// The publisher, local monitor and public listener share one browser, no storage.
const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const readline = require("node:readline");

module.exports = async function aircheck({ browser, origin, capture, screens }) {
  const commands = readline.createInterface({ input: process.stdin });
  const replies = commands[Symbol.asyncIterator]();
  async function command(name) {
    process.stdout.write(name + "\n");
    const reply = await replies.next();
    assert(!reply.done, "Fixture stopped");
    return reply.value;
  }
  const publicOrigin = await command("aircheck");
  const report = { errors: [], writes: [], privateRequests: [], devices: [] };
  const contexts = [];
  async function open(base, width = 1440) {
    const ctx = await browser.newContext({ locale: "ko-KR", viewport: { width, height: 960 }, serviceWorkers: "block" });
    contexts.push(ctx);
    ctx.setDefaultTimeout(15000);
    await ctx.route("**/*", route => {
      const request = route.request();
      const url = new URL(request.url());
      if (!["GET", "HEAD"].includes(request.method())) report.writes.push(url.pathname);
      if (base === publicOrigin && url.pathname.startsWith("/studio/")) report.privateRequests.push(url.pathname);
      if (url.origin !== base || !["GET", "HEAD"].includes(request.method())) return route.abort();
      return route.continue();
    });
    await ctx.exposeBinding("deviceUsed", (_, name) => report.devices.push(name));
    await ctx.addInitScript(() => {
      for (const method of ["getUserMedia", "getDisplayMedia"]) {
        if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices, method, {
          value: async () => { await window.deviceUsed(method); throw new Error("No devices"); },
        });
      }
      // Measure only the receiver's real output node. Never insert a source.
      const connect = AudioNode.prototype.connect;
      const start = AudioBufferSourceNode.prototype.start;
      window.starts = 0;
      AudioBufferSourceNode.prototype.start = function (...args) {
        if (this.buffer?.duration > 1) window.starts++;
        return start.apply(this, args);
      };
      AudioNode.prototype.connect = function (...args) {
        if (this instanceof AnalyserNode && args[0] === this.context.destination) window.bus = this;
        return connect.apply(this, args);
      };
      window.signal = () => {
        if (!window.bus) return null;
        const samples = new Float32Array(window.bus.fftSize);
        window.bus.getFloatTimeDomainData(samples);
        const energy = samples.reduce((sum, x) => sum + x * x, 0);
        const cycles = samples.filter((x, i) => x > 0 && samples[i - 1] <= 0).length;
        return { starts: window.starts, contextTime: window.bus.context.currentTime,
          rms: Math.sqrt(energy / samples.length), cycles, size: samples.length, rate: window.bus.context.sampleRate };
      };
    });
    const page = await ctx.newPage();
    page.on("pageerror", error => report.errors.push(error.message));
    page.on("websocket", socket => {
      if (base === publicOrigin) report.privateRequests.push(new URL(socket.url()).pathname);
    });
    return page;
  }
  const publicPage = await open(publicOrigin);
  const desk = await open(origin);
  const monitor = await open(origin, 390);
  async function readStatus() {
    return (await desk.request.get(origin + "/studio/status?ch=main")).json();
  }
  const signal = page => page.evaluate(() => window.signal());
  const expectTone = (page, hz) => page.waitForFunction(target => {
    const s = window.signal();
    return s && s.rms > 0 && Math.abs(s.cycles - target * s.size / s.rate) <= 1;
  }, hz);
  try {
    await publicPage.goto(publicOrigin + "/?ch=main");
    await publicPage.waitForSelector("#air-screen:visible");
    assert(!await publicPage.isVisible("#studio-link"));
    assert(!await publicPage.isVisible("#studio-watch"));
    const tuneAt = performance.now();
    await publicPage.click("#tune");
    await publicPage.waitForFunction(() => window.signal()?.rms > 0 || !document.getElementById("hear").hidden);
    report.unmute = await publicPage.isVisible("#hear");
    if (report.unmute) await publicPage.click("#hear");
    await expectTone(publicPage, 1000);
    report.firstToneMs = Math.round(performance.now() - tuneAt);
    report.before = await signal(publicPage);
    const first = performance.now();
    await publicPage.click("#air-screen");
    await publicPage.waitForSelector("#studio-screen[aria-label]:visible");
    report.firstPublicFrameMs = Math.round(performance.now() - first);
    report.canvas = await publicPage.locator("#studio-screen").evaluate(el => [el.width, el.height]);
    assert.deepEqual(report.canvas, [1920, 1080]);
    await capture(publicPage, "visual-receiver");
    await publicPage.click("#air-screen");
    await publicPage.waitForSelector("#studio-screen", { state: "hidden" });
    await publicPage.click("#air-screen");
    await publicPage.waitForSelector("#studio-screen[aria-label]:visible");
    await expectTone(publicPage, 1000);
    report.after = await signal(publicPage);
    assert.equal(report.after.starts, report.before.starts);
    assert(report.after.contextTime > report.before.contextTime);
    await publicPage.setViewportSize({ width: 390, height: 844 });
    await capture(publicPage, "visual-mobile-receiver");
    await publicPage.setViewportSize({ width: 320, height: 640 });
    await capture(publicPage, "visual-narrow-receiver");

    await desk.goto(origin + "/studio?ch=main");
    await desk.click("#auto-toggle");
    await desk.check("#hls-enable");
    const started = performance.now();
    await desk.click("#toggle");
    const readyTime = desk.waitForSelector("#hls-tv[href]")
      .then(() => Math.round(performance.now() - started), () => null);
    await desk.waitForSelector("body[data-sending]");
    report.firstAcceptedMs = Math.round(performance.now() - started);
    // Break only the viewer's first WebSocket. Its replacement must use the
    // same publisher identity and paint again, without a second user gesture.
    const joins = [];
    let drop;
    await monitor.routeWebSocket("**/studio/watch?*", socket => {
      joins.push(new URL(socket.url()).searchParams.get("follow"));
      const server = socket.connectToServer();
      drop = async () => {
        await socket.close({ code: 1011, reason: "Test transport lost" });
        await server.close();
      };
    });
    await monitor.goto(origin + "/?ch=main&video=1");
    await monitor.waitForSelector("#studio-screen:visible");
    report.firstLocalFrameMs = Math.round(performance.now() - started);
    const previous = (await readStatus()).transmission;
    const rejoinAt = performance.now();
    await drop();
    await monitor.waitForSelector("#studio-screen", { state: "hidden" });
    await monitor.waitForSelector("#studio-screen:visible");
    report.recoveryMs = Math.round(performance.now() - rejoinAt);
    assert.equal(joins[0], "current");
    assert.match(joins[1], /^[a-f0-9]{32}$/);
    report.bothPlaylistsMs = await readyTime;
    assert(report.bothPlaylistsMs, "No media playlists");
    const ready = (await readStatus()).transmission;
    report.publishedCanvas = await desk.locator("#output").evaluate(el => [el.width, el.height]);
    assert.deepEqual(report.publishedCanvas, [ready.output.width, ready.output.height]);
    assert(ready.painted > previous.painted);
    const links = ready.output.playlists;
    report.media = {};
    for (const [name, link] of Object.entries(links)) {
      const result = await desk.request.get(origin + link);
      assert.equal(result.status(), 200);
      assert.equal((await publicPage.request.get(publicOrigin + link)).status(), 404);
      assert.equal((await desk.request.get(origin + link, { headers: { Forwarded: "for=127.0.0.1" } })).status(), 404);
      assert.equal((await desk.request.get(origin + link.replace("/main/", "/cinema/"))).status(), 404);
      const manifest = await result.text();
      const init = manifest.match(/#EXT-X-MAP:URI="([^"]+)"/)[1];
      const segment = manifest.split("\n").find(row => row && !row.startsWith("#"));
      report.media[name] = {};
      for (const file of [init, segment]) {
        const asset = new URL(file, origin + link);
        const received = await desk.request.get(asset.href);
        assert.equal(received.status(), 200);
        assert.equal(received.headers()["content-type"], name === "tv" ? "video/mp4" : "audio/mp4");
        report.media[name][file] = (await received.body()).length;
        assert(report.media[name][file] > 0);
        assert.equal((await desk.request.get(asset.href + ".tmp")).status(), 404);
        assert.equal((await publicPage.request.get(publicOrigin + asset.pathname)).status(), 404);
      }
    }
    const recording = command("record");
    await capture(desk, "simulcast");
    await expectTone(publicPage, 2000);
    report.independent = await signal(publicPage);
    await desk.waitForSelector("#hls-sound[data-sound=unapproved]");
    await capture(desk, "simulcast-muted");
    await expectTone(publicPage, 1000);
    await desk.waitForSelector("#hls-sound[data-sound=air]");
    await desk.waitForSelector("#hls-sound[data-sound=unreadable]");
    await publicPage.setViewportSize({ width: 1440, height: 960 });
    await publicPage.waitForFunction(() => document.getElementById("studio-screen")
      .getAttribute("aria-label")?.includes("지금은 보이는 라디오"));
    await capture(publicPage, "visual-speech-receiver");
    await desk.setViewportSize({ width: 390, height: 844 });
    await capture(desk, "simulcast-mobile");
    assert.equal(await recording, "recorded");
    const steady = (await readStatus()).transmission;
    report.delivery = { ...steady, output: { ...steady.output, playlists: undefined } };
    assert(steady.output.silent_blocks > 0);
    assert.equal(steady.viewers, 1);
    const rolled = await desk.request.get(origin + links.tv);
    const sequence = (await rolled.text()).match(/#EXT-X-MEDIA-SEQUENCE:(\d+)/);
    report.mediaSequence = Number(sequence[1]);
    assert(report.mediaSequence > 0);
    assert.equal(await command("revoke"), "revoked");
    assert.equal((await desk.request.get(origin + links.tv)).status(), 404);
    assert.equal((await desk.request.get(origin + links.radio)).status(), 404);
    await desk.waitForSelector("#hls-state[data-state=revoked]");
    assert(await monitor.isVisible("#studio-screen"));
    assert((await readStatus()).transmission.painted > steady.painted);
    await desk.click("#toggle");
    await monitor.waitForSelector("#studio-screen", { state: "hidden" });
    assert.equal(await monitor.getAttribute("#studio-watch", "aria-pressed"), "false");
    report.joins = joins.length;
    assert.equal(joins.length, 2);
    assert.deepEqual(report.errors, []);
    assert.deepEqual(report.devices, []);
    assert.deepEqual(report.writes, []);
    assert.deepEqual(report.privateRequests, []);
    console.log(JSON.stringify(report));
  } catch (error) {
    console.error("Aircheck failed", report, await readStatus(), await publicPage.evaluate(() => ({
      signal: window.signal?.(), state: window.bus?.context?.state, starts: window.starts,
    })));
    for (const [tab, id] of [[desk, "desk"], [monitor, "monitor"], [publicPage, "public"]]) {
      await tab.screenshot({ path: path.join(screens, "error-" + id + ".png"), fullPage: true });
    }
    throw error;
  } finally {
    await fs.writeFile(path.join(screens, "delivery.json"), JSON.stringify(report, null, 2));
    commands.close();
    for (const context of contexts) await context.close();
  }
};
