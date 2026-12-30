// The publisher, local monitor and public listener share one browser, no storage.
const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const readline = require("node:readline");
const { pathToFileURL } = require("node:url");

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
  let holdStage, holdCinema, holdStatus;
  async function open(base, width = 1440) {
    const ctx = await browser.newContext({ locale: "ko-KR", viewport: { width, height: 960 }, serviceWorkers: "block" });
    contexts.push(ctx);
    ctx.setDefaultTimeout(15000);
    await ctx.route("**/*", async route => {
      const request = route.request();
      const url = new URL(request.url());
      if (!["GET", "HEAD"].includes(request.method())) report.writes.push(url.pathname);
      if (base === publicOrigin && url.pathname.startsWith("/studio/")) report.privateRequests.push(url.pathname);
      if (url.origin !== base || !["GET", "HEAD"].includes(request.method())) return route.abort();
      if (holdStatus && base === origin && url.pathname === "/studio/status") await holdStatus;
      if (holdCinema && base === publicOrigin && url.pathname === "/on-air"
          && url.searchParams.get("ch") === "cinema") await holdCinema;
      if (holdStage && base === publicOrigin && url.pathname.startsWith("/media/")) await holdStage;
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
      const draw = CanvasRenderingContext2D.prototype.drawImage;
      const send = WebSocket.prototype.send;
      window.jpegByScene = {};
      WebSocket.prototype.send = function (data) {
        if (data instanceof Blob && data.type === "image/jpeg" && new URL(this.url).pathname === "/studio/publish") {
          const name = document.getElementById("sending-scene").textContent;
          window.jpegByScene[name] = Math.max(window.jpegByScene[name] || 0, data.size);
        }
        return send.apply(this, arguments);
      };
      window.monitorPictures = 0;
      CanvasRenderingContext2D.prototype.drawImage = function (...args) {
        const result = draw.apply(this, args);
        if (this.canvas.id === "studio-screen" && args[0] instanceof ImageBitmap) window.monitorPictures++;
        return result;
      };
      window.starts = 0;
      AudioBufferSourceNode.prototype.start = function (...args) {
        if (this.buffer?.duration > 1) {
          window.starts++;
          window.lastSource = this;
        }
        return start.apply(this, args);
      };
      AudioNode.prototype.connect = function (...args) {
        if (this instanceof AnalyserNode && args[0] === this.context.destination) window.bus = this;
        return connect.apply(this, args);
      };
      window.signal = (frequency, speech = false) => {
        if (!window.bus) return null;
        const samples = new Float32Array(window.bus.fftSize);
        window.bus.getFloatTimeDomainData(samples);
        const energy = samples.reduce((sum, x) => sum + x * x, 0);
        // Only speech can be sped up to catch the station clock. Read
        // the scheduled rate and independently measure the resulting tone.
        const speed = speech ? window.lastSource?.playbackRate.value ?? 1 : 1;
        const target = frequency * speed;
        const crossing = [];
        for (let i = 1; i < samples.length; i++) {
          const a = samples[i - 1], b = samples[i];
          if (a <= 0 && b > 0) crossing.push(i - b / (b - a));
        }
        const cycles = crossing.length;
        const hz = cycles >= 2 ? (cycles - 1) * window.bus.context.sampleRate / (crossing.at(-1) - crossing[0]) : 0;
        let fraction = 0;
        if (target && energy) {
          let sine = 0, cosine = 0;
          for (const [index, sample] of samples.entries()) {
            const angle = 2 * Math.PI * target * index / window.bus.context.sampleRate;
            sine += sample * Math.sin(angle);
            cosine += sample * Math.cos(angle);
          }
          fraction = 2 * (sine ** 2 + cosine ** 2) / (energy * samples.length);
        }
        return { starts: window.starts, contextTime: window.bus.context.currentTime, fraction, speed, hz,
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
  async function playback(page, route) {
    const button = page.locator("#return-" + route);
    const player = page.locator("#return-playback " + (route === "tv" ? "video" : "audio"));
    await button.click();
    const first = await player.evaluate(el => new Promise((resolve, reject) => {
      function playback() { resolve(el.currentTime); }
      if (!el.paused && !el.seeking && el.readyState >= 3) playback();
      else {
        el.addEventListener("playing", playback, { once: true });
        el.addEventListener("error", () => reject(new Error("Cannot play local output")), { once: true });
        setTimeout(() => reject(new Error("No playback")), 12000);
      }
    }));
    await page.waitForFunction(t => {
      const p = document.querySelector("#return-playback video, #return-playback audio");
      return p && !p.paused && !p.seeking && p.readyState >= 2 && p.currentTime > t + .5;
    }, first);
    const stats = await player.evaluate(p => ({
      at: p.currentTime, width: p.videoWidth, height: p.videoHeight, muted: p.muted,
      totalFrames: p.getVideoPlaybackQuality?.().totalVideoFrames, dropped: p.getVideoPlaybackQuality?.().droppedVideoFrames,
      buffered: p.buffered.length, backend: p.src.startsWith("blob:") ? "mse" : "native",
    }));
    assert(!stats.muted && stats.buffered > 0);
    assert(await page.isVisible("#return-buffer"));
    if (stats.totalFrames) await page.waitForSelector("#return-quality:visible");
    if (route === "radio") assert(await page.isHidden("#return-quality"));
    assert.equal(await page.locator("#return-playback :is(video, audio)").count(), 1);
    assert.equal(await button.getAttribute("aria-pressed"), "true");
    return { first, ...stats };
  }

  async function released(player) {
    assert(await player.evaluate(p => p.paused && !p.isConnected && !p.hasAttribute("src")));
    await player.dispose();
  }

  async function checkReturn(desk, output) {
    const result = report.returnPlayback = {};
    assert.equal(await desk.locator("#return-playback :is(video, audio)").count(), 0);
    result.tv = await playback(desk, "tv");
    assert.equal(result.tv.width, output.width);
    assert.equal(result.tv.height, output.height);
    await capture(desk, "return-tv");
    const tv = await desk.locator("#return-playback video").elementHandle();
    result.radio = await playback(desk, "radio");
    await released(tv);
    const radio = await desk.locator("#return-playback audio").elementHandle();
    await desk.locator("#return-volume").press("Home");
    assert.equal(await radio.evaluate(p => p.volume), 0);
    await desk.locator("#return-volume").press("End");
    assert.equal(await radio.evaluate(p => p.volume), 1);
    await capture(desk, "return-radio");
    await desk.click("#return-stop");
    await released(radio);
    assert.equal(await desk.evaluate(() => document.activeElement.id), "return-radio");
    assert.equal((await readStatus()).transmission.output.state, "live");
    result.retry = await playback(desk, "tv");
    return desk.locator("#return-playback video").elementHandle();
  }

  async function pictureModules() {
    // Discover the full transitive import graph in a fresh context with no
    // hints. A changed dependency should not quietly add a round trip.
    const page = await open(publicOrigin);
    try {
      await page.goto(publicOrigin + "/?ch=main");
      await page.waitForSelector("#air-screen:visible");
      const paths = [];
      page.on("request", request => {
        const url = new URL(request.url());
        if (url.origin === publicOrigin && request.resourceType() === "script") paths.push(url.pathname);
      });
      await page.evaluate(async () => { await import("/air_screen.mjs"); });
      assert(paths.includes("/air_screen.mjs"));
      return paths.sort();
    } finally {
      await page.close();
    }
  }

  async function automaticPicture(modules) {
    const page = await open(publicOrigin);
    const early = [];
    page.on("request", request => {
      const path = new URL(request.url()).pathname;
      if (modules.includes(path)) early.push(path);
    });
    // Hold the station and the final painting dependency independently.
    // A listener can still cancel before a single pixel has arrived.
    let configure, paint;
    const station = new Promise(resolve => { configure = resolve; });
    const art = new Promise(resolve => { paint = resolve; });
    await page.route("**/station?*", async route => { await station; await route.continue(); });
    await page.route("**/art.js", async route => { await art; await route.continue(); });
    try {
      const drawing = page.waitForRequest("**/art.js");
      const opening = page.waitForResponse(publicOrigin + "/on-air?ch=main");
      await page.goto(publicOrigin + "/?ch=main&video=auto", { waitUntil: "domcontentloaded" });
      const first = await (await opening).json();
      assert.equal(first.channel.id, "main");
      assert(first.playing.id);
      assert(await page.isHidden("#air-screen"));
      assert(await page.isHidden("#studio-screen"));
      assert.equal(await page.evaluate(() => window.starts), 0);
      const supported = await page.evaluate(() =>
        Boolean(document.createElement("link").relList.supports?.("modulepreload")));
      if (!supported) configure();
      await drawing;
      if (supported) {
        const hints = await page.evaluate(() => Array.from(document.querySelectorAll("link[rel=modulepreload]"),
          link => new URL(link.href).pathname));
        assert.deepEqual(hints.sort(), modules);
        await Promise.all(modules.filter(path => !early.includes(path))
          .map(path => page.waitForRequest(publicOrigin + path)));
        assert.deepEqual(early.slice().sort(), modules);
        assert(await page.isHidden("#air-screen"));
      }
      configure();
      const toggle = page.locator("#air-screen");
      await page.click("#air-screen[aria-pressed=true]");
      const drawn = page.waitForResponse("**/art.js");
      paint();
      assert((await drawn).ok());
      // Wait for the same module graph as the pending activation.
      await page.evaluate(async () => { await import("/air_screen.mjs"); });
      assert(await page.isHidden("#studio-screen"));
      assert.equal(await toggle.getAttribute("aria-pressed"), "false");
      await toggle.click();
      await page.waitForSelector("#studio-screen[aria-label]:visible");
      assert.deepEqual(early.sort(), modules);
      report.automatic = { supported, modules, earlySegment: first.playing.id, starts: await page.evaluate(() => window.starts) };
      assert.equal(report.automatic.starts, 0);
    } finally {
      configure();
      paint();
      await page.close();
    }
  }

  async function stopOnFirstPicture() {
    // Release the first real JPEG between pointer down and up. A new
    // canvas or fullscreen button must not displace Stop feed.
    const cancelling = await open(origin, 390);
    let permit, timer;
    const firstFrame = new Promise(resolve => { permit = resolve; });
    await cancelling.routeWebSocket("**/studio/watch?*", socket => {
      const server = socket.connectToServer();
      let first = true;
      server.onMessage(message => {
        if (first && typeof message !== "string") {
          first = false;
          permit(() => socket.send(message));
        } else socket.send(message);
      });
    });
    await cancelling.goto(origin + "/?ch=main");
    const stop = cancelling.locator("#studio-watch");
    await stop.click();
    const releasePicture = await Promise.race([firstFrame, new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("No first JPEG")), 7500);
    })]).finally(() => clearTimeout(timer));
    const button = await stop.boundingBox();
    assert(button && await cancelling.isHidden("#studio-screen"));
    await cancelling.mouse.move(button.x + button.width / 2, button.y + button.height / 2);
    await cancelling.mouse.down();
    releasePicture();
    await cancelling.waitForSelector("#studio-screen:visible");
    await cancelling.mouse.up();
    report.cancelled = await cancelling.isHidden("#studio-screen") && await stop.getAttribute("aria-pressed") === "false";
    assert(report.cancelled);
    await cancelling.close();
  }
  const publicPage = await open(publicOrigin);
  const desk = await open(origin);
  const monitor = await open(origin, 390);
  async function readStatus() {
    return (await desk.request.get(origin + "/studio/status?ch=main")).json();
  }
  const signal = page => page.evaluate(() => window.signal());
  async function expectTone(page, hz, speech = false) {
    const sample = await page.waitForFunction(({ target, speech }) => {
      const s = window.signal(target, speech);
      if (!s || s.speed < 1 || s.speed > 1.06001) return false;
      const expected = target * s.speed;
      if (s.rms > .001 && s.fraction > .8 && Math.abs(s.hz - expected) < expected * .01
          && Math.abs(s.cycles - expected * s.size / s.rate) <= 1) return s;
    }, { target: hz, speech });
    try { return await sample.jsonValue(); }
    finally { await sample.dispose(); }
  }
  try {
    const modules = await pictureModules();
    await automaticPicture(modules);
    const pictureRequests = [];
    publicPage.on("request", request => {
      const file = new URL(request.url()).pathname;
      if (modules.includes(file)) pictureRequests.push(file);
    });
    await publicPage.goto(publicOrigin + "/?ch=main");
    await publicPage.waitForSelector("#air-screen:visible");
    assert(!await publicPage.isVisible("#studio-link"));
    assert(!await publicPage.isVisible("#studio-watch"));
    const tuneAt = performance.now();
    await publicPage.click("#tune");
    await publicPage.waitForFunction(() => window.signal()?.rms > 0 || !document.getElementById("hear").hidden);
    report.unmute = await publicPage.isVisible("#hear");
    if (report.unmute) await publicPage.click("#hear");
    report.before = await expectTone(publicPage, 1000, true);
    report.firstToneMs = Math.round(performance.now() - tuneAt);
    assert.deepEqual(pictureRequests, []);
    const first = performance.now();
    await publicPage.click("#air-screen");
    await publicPage.waitForSelector("#studio-screen[aria-label]:visible");
    report.firstPublicFrameMs = Math.round(performance.now() - first);
    report.pictureRequests = pictureRequests;
    assert.deepEqual(pictureRequests.slice().sort(), modules);
    report.canvas = await publicPage.locator("#studio-screen").evaluate(el => [el.width, el.height]);
    assert.deepEqual(report.canvas, [1920, 1080]);
    await capture(publicPage, "visual-receiver");
    report.motion = await publicPage.evaluate(async () => {
      const screen = document.getElementById("studio-screen");
      const probe = document.createElement("canvas");
      probe.width = 160;
      probe.height = 90;
      const pen = probe.getContext("2d", { willReadFrequently: true });
      const start = performance.now();
      let prior, changed = 0, callbacks = 0, minimumRms = Infinity;
      do {
        await new Promise(requestAnimationFrame);
        pen.drawImage(screen, 0, 0, probe.width, probe.height);
        const now = pen.getImageData(0, 0, probe.width, probe.height).data;
        if (prior && now.some((value, i) => value !== prior[i])) changed++;
        prior = now;
        callbacks++;
        minimumRms = Math.min(minimumRms, window.signal().rms);
      } while (performance.now() - start < 1500);
      return { elapsedMs: Math.round(performance.now() - start), changed, callbacks, minimumRms };
    });
    assert(report.motion.changed > 1 && report.motion.minimumRms > 0);

    await publicPage.click("#air-screen");
    await publicPage.waitForSelector("#studio-screen", { state: "hidden" });
    await publicPage.click("#air-screen");
    await publicPage.waitForSelector("#studio-screen[aria-label]:visible");
    report.after = await expectTone(publicPage, 1000, true);
    assert.equal(report.after.starts, report.before.starts);
    assert(report.after.contextTime > report.before.contextTime);
    // Firefox retains the last layout of a closed details subtree after
    // a resize. Open the panels and check the geometry of actual controls.
    await publicPage.evaluate(() => {
      for (const panel of ["listener-mix", "request-inbox"]) document.getElementById(panel).open = true;
    });
    await publicPage.waitForSelector("#mix-panel-mute:visible");
    await publicPage.waitForSelector("#inbox-refresh:visible");
    await publicPage.setViewportSize({ width: 390, height: 844 });
    await publicPage.waitForFunction(() => document.getElementById("studio-screen").width === 960);
    report.mobileCanvas = await publicPage.locator("#studio-screen").evaluate(el => [el.width, el.height]);
    await capture(publicPage, "visual-mobile-receiver");
    if (await publicPage.isVisible("#picture-fullscreen")) {
      await publicPage.click("#picture-fullscreen");
      await publicPage.waitForFunction(() => document.fullscreenElement === document.getElementById("studio-screen")
        || !document.getElementById("studio-message").hidden);
      report.fullscreen = await publicPage.evaluate(() => !!document.fullscreenElement);
      if (report.fullscreen) {
        await publicPage.waitForFunction(() => document.getElementById("studio-screen").width === 1920);
        await publicPage.screenshot({ path: path.join(screens, "visual-fullscreen.png") });
        await publicPage.evaluate(() => document.exitFullscreen());
        await publicPage.waitForFunction(() => document.getElementById("studio-screen").width === 960);
      }
    }
    await expectTone(publicPage, 1000, true);
    assert.equal((await signal(publicPage)).starts, report.before.starts);
    await publicPage.setViewportSize({ width: 320, height: 640 });
    await capture(publicPage, "visual-narrow-receiver");
    await publicPage.evaluate(() => {
      for (const panel of ["listener-mix", "request-inbox"]) document.getElementById(panel).open = false;
    });

    await desk.goto(origin + "/studio?ch=main");
    const before = await readStatus();
    assert(!before.occupied && !before.transmission);
    // readStatus() and the page's own initial status read can complete
    // in either order. A hidden button cannot receive a keyboard event.
    await desk.waitForSelector("#sample:visible:not([aria-disabled])");
    await desk.focus("#sample");
    assert.equal(await desk.evaluate(() => document.activeElement.id), "sample");
    const sampling = performance.now();
    const [measured] = await Promise.all([
      desk.waitForResponse(origin + "/studio/signal?ch=main"), desk.keyboard.press("Enter"),
    ]);
    assert.equal(measured.status(), 200);
    const input = await measured.json();
    assert.equal(input.channel, "main");
    assert.equal(input.input_revision, before.input_revision);
    assert.equal(input.segment, before.programme.segment);
    assert.equal(input.sound, "air");
    assert.equal(input.frames, input.sample_rate);
    assert.equal(input.sample_rate, 48000);
    assert(input.offset > 0);
    assert.equal(input.peak_dbfs.length, before.profile.channels);
    await desk.waitForSelector("#sample-result[data-signal]:visible");
    assert.equal(await desk.evaluate(() => document.activeElement.id), "sample");
    report.input = { ...input, elapsedMs: Math.round(performance.now() - sampling) };
    await capture(desk, "input");
    await desk.setViewportSize({ width: 320, height: 640 });
    await capture(desk, "input-mobile");
    // The channel, current item and profile remain identical. A change
    // only to the approved recordings must invalidate the earlier peak.
    assert.equal(await command("other-grant"), "other-grant");
    await desk.waitForSelector("#sample-result", { state: "hidden" });
    const changed = await readStatus();
    assert.equal(changed.programme.segment, input.segment);
    assert.deepEqual(changed.profile, before.profile);
    assert.notEqual(changed.input_revision, before.input_revision);
    const retry = desk.waitForResponse(origin + "/studio/signal?ch=main");
    await desk.keyboard.press("Enter");
    assert.equal((await (await retry).json()).sound, "unapproved");
    await desk.waitForSelector("#sample-result:visible");
    await desk.waitForFunction(() => !document.getElementById("sample").hasAttribute("aria-disabled"));
    assert.equal(await desk.getAttribute("#sample-result", "data-signal"), null);
    await capture(desk, "input-denied");
    // Even a valid peak cannot stand for the approval the operator saw
    // if only the grant changed before the next status refresh.
    let resumeStatus;
    holdStatus = new Promise(resolve => { resumeStatus = resolve; });
    try {
      await desk.waitForRequest(origin + "/studio/status?ch=main");
      assert.equal(await command("restore-grant"), "restore-grant");
      const checking = desk.waitForResponse(origin + "/studio/signal?ch=main");
      await desk.keyboard.press("Enter");
      const restored = await (await checking).json();
      assert.equal(restored.sound, "air");
      assert.notEqual(restored.input_revision, changed.input_revision);
      await desk.waitForSelector("#sample-result[data-reason=approval]:visible");
      assert.equal(await desk.getAttribute("#sample-result", "data-signal"), null);
      await capture(desk, "input-approval-changed");
    } finally {
      holdStatus = null;
      resumeStatus();
    }
    await desk.selectOption("#channel", "cinema");
    await desk.waitForSelector("#hls-help:visible");
    await desk.click("#hls-help summary");
    await desk.waitForSelector("#hls-disabled:visible");
    assert(await desk.isVisible("#panel-approval"));
    assert(await desk.isHidden("#sample-result"));
    await desk.selectOption("#channel", "main");
    await desk.waitForSelector("#sample:visible");
    assert(await desk.isHidden("#hls-disabled"));
    assert(await desk.isVisible("#panel-approval"));
    assert(await desk.locator("#hls-help").evaluate(el => el.scrollWidth <= el.clientWidth));
    await capture(desk, "panel-approval");
    await desk.click("#hls-help summary");
    assert(await desk.isHidden("#sample-result"));
    await desk.setViewportSize({ width: 1440, height: 960 });
    const after = await readStatus();
    assert(!after.occupied && !after.transmission);
    assert.equal(before.programme.segment, after.programme.segment);
    assert.equal((await signal(publicPage)).starts, report.before.starts);
    await desk.click("#auto-toggle");
    assert(await desk.isHidden("#encoder-choice"));
    await desk.check("#hls-enable");
    const useWorker = after.profile.height === 1080 && browser.browserType().name() === "chromium";
    assert(!(await desk.isChecked("#separate-jpeg")));
    if (useWorker) {
      await desk.check("#separate-jpeg");
      await desk.uncheck("#hls-enable");
      assert(await desk.isHidden("#encoder-choice"));
      assert(!(await desk.isChecked("#separate-jpeg")));
      await desk.check("#hls-enable");
      await desk.check("#separate-jpeg");
    } else if (after.profile.height !== 1080) {
      assert(await desk.isHidden("#encoder-choice"));
    }
    const started = performance.now();
    await desk.click("#toggle");
    const readyTime = desk.waitForSelector("#hls-tv[href]")
      .then(() => Math.round(performance.now() - started), () => null);
    await desk.waitForSelector("body[data-sending]");
    assert(await desk.isHidden("#sample"));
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
    report.receivedCanvas = await monitor.locator("#studio-screen").evaluate(el => [el.width, el.height]);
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
    assert.deepEqual(report.receivedCanvas, report.publishedCanvas);
    assert(ready.painted > previous.painted);
    report.tonePeakDbfs = ready.output.pcm_peak_dbfs;
    const expectedDbfs = ready.output.channels === 2 ? -23.5 : -20.5;
    assert(Math.abs(report.tonePeakDbfs - expectedDbfs) < 1.5, "Missing input peak");
    for (const peak of report.input.peak_dbfs) {
      assert(Number.isFinite(peak) && Math.abs(peak - report.tonePeakDbfs) < .5);
    }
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
    await desk.waitForSelector("#hls-interval:visible");
    const stereo = ready.output.channels === 2;
    const inputPanel = desk.locator("#stereo-input");
    const stereoMonitor = desk.locator("#stereo-monitor");
    const warning = desk.locator("#low-input");
    // Before any warning there must already be a status object for AT.
    // Keep its identity through a low channel and the subsequent recovery.
    const cdp = stereo && browser.browserType().name() === "chromium"
      ? await desk.context().newCDPSession(desk) : null;
    const accessible = [];
    async function checkStatus(text) {
      assert.equal(await warning.textContent(), text);
      if (!cdp) return;
      const { root } = await cdp.send("DOM.getDocument");
      const { nodeId } = await cdp.send("DOM.querySelector", { nodeId: root.nodeId, selector: "#low-input" });
      const { nodes } = await cdp.send("Accessibility.getPartialAXTree", { nodeId });
      const status = nodes.find(n => n.role?.value === "status" && !n.ignored);
      assert(status, "Input warning missing from the accessibility tree");
      const prop = key => status.properties.find(p => p.name === key)?.value.value;
      assert.equal(prop("live"), "polite");
      assert.equal(prop("atomic"), true);
      const name = nodes.filter(n => n.parentId === status.nodeId && n.role?.value === "StaticText")
        .map(n => n.name.value).join("");
      assert.equal(name, text);
      const domId = status.backendDOMNodeId;
      assert(domId && (!accessible.length || accessible[0].domId === domId));
      accessible.push({ domId, name, live: prop("live"), atomic: prop("atomic") });
    }
    if (stereo) {
      await inputPanel.waitFor();
      const both = ready.output.stereo_input;
      assert.equal(both.low, null);
      assert(both.peak_dbfs.every(v => Number.isFinite(v) && Math.abs(v - expectedDbfs) < 1.5));
      assert.equal(both.end_frame % (ready.output.fps / 2), 0);
      report.centred = both;
      await checkStatus("");
    } else {
      assert.equal(ready.output.stereo_input, undefined);
      assert(await inputPanel.isHidden());
    }
    // The fixture can close during a failed browser assertion. Preserve
    // that failure instead of losing it to an unhandled read rejection.
    const recording = command("record").catch(error => error);
    await capture(desk, "simulcast");
    report.independent = await expectTone(publicPage, 2000, true);
    await desk.waitForSelector("#hls-sound[data-sound=unapproved]");
    await desk.waitForFunction(() => document.getElementById("hls-peak").value === -60);
    await capture(desk, "simulcast-muted");
    // Observe the independent listener and the short-lived private
    // warning in parallel. The following speech is not the test tone.
    async function singleChannel() {
      if (!stereo) return;
      await desk.waitForFunction(() => document.getElementById("peak-left").value > -30
        && document.getElementById("peak-right").value < -60 && document.getElementById("low-input").textContent);
      const value = await stereoMonitor.evaluate(el => ({
        levels: Array.from(el.querySelectorAll("meter"), m => m.value),
        warning: el.querySelector("#low-input").textContent,
        history: el.querySelector("#low-history").textContent,
      }));
      const [left, right, mono] = value.levels;
      assert(left > -30 && right < -60 && Math.abs(left - mono - 6) < .3);
      assert(value.warning && value.history);
      await checkStatus(value.warning);
      const live = (await readStatus()).transmission.output.stereo_input;
      assert.equal(live.last_low.input, "right");
      assert(live.low_windows > 0);
      report.rightLow = { ...value, live };
      await stereoMonitor.screenshot({ path: path.join(screens, "right-low.png") });
    }
    [report.master] = await Promise.all([
      expectTone(publicPage, 1000),
      singleChannel(),
      desk.waitForSelector("#hls-sound[data-sound=air]")
        .then(() => desk.waitForSelector("#hls-sound[data-sound=unreadable]")),
    ]);
    await publicPage.setViewportSize({ width: 1440, height: 960 });
    await publicPage.waitForFunction(() => document.getElementById("studio-screen")
      .getAttribute("aria-label")?.includes("지금은 보이는 라디오"));
    await publicPage.waitForFunction(() => document.getElementById("studio-screen").width === 1920);
    await capture(publicPage, "visual-speech-receiver");
    await desk.setViewportSize({ width: 390, height: 844 });
    await capture(desk, "simulcast-mobile");
    // The transient warning has cleared. Cross-check the downloaded
    // frame ranges before a long relay test can evict the first events.
    await desk.click("#silence-count");
    await desk.waitForSelector("#silence-list [data-state=unreadable]");
    const save = desk.waitForEvent("download");
    await desk.click("#silence-save");
    const file = path.join(screens, "silences.json");
    await (await save).saveAs(file);
    const log = JSON.parse(await fs.readFile(file, "utf8"));
    const atSave = (await readStatus()).transmission.output;
    assert.equal(log.fps, atSave.fps);
    if (stereo) {
      report.afterLow = atSave.stereo_input;
      assert.equal(report.afterLow.low, null);
      assert(report.afterLow.low_windows >= report.rightLow.live.low_windows);
      assert.equal(report.afterLow.last_low.input, "right");
      await checkStatus("");
      report.warningStatus = accessible;
      if (cdp) await cdp.detach();
      assert(await desk.isVisible("#low-history"));
      assert(await stereoMonitor.evaluate(el => el.scrollWidth <= el.clientWidth));
    } else {
      assert(await inputPanel.isHidden());
    }
    const observed = atSave.silence_history;
    // New events may have closed during the browser's file download.
    const since = observed.completed - log.completed;
    assert(since >= 0);
    const common = observed.recent.slice(since);
    assert(common.length > 0);
    assert.deepEqual(common, log.recent.slice(0, common.length));
    report.historyAtDownload = observed;
    const history = log.recent;
    const denied = history.find(row => row.state === "unapproved");
    const lost = history.find(row => row.state === "unreadable");
    assert(denied && lost && denied.end_frame < lost.start_frame);
    assert(Math.abs((denied.end_frame - denied.start_frame) / log.fps - 4) < .35);
    assert(Math.abs((lost.end_frame - lost.start_frame) / log.fps - 2) < .35);
    assert(await desk.locator("#silence-list li").count() >= history.length);
    await capture(desk, "input-silences");
    await desk.click("#silence-count");
    const outcome = await recording;
    if (outcome instanceof Error) throw outcome;
    assert.equal(outcome, "recorded");
    const steady = (await readStatus()).transmission;
    report.delivery = { ...steady, output: { ...steady.output, playlists: undefined } };
    report.jpegByScene = await desk.evaluate(() => window.jpegByScene);
    report.encoder = await desk.getAttribute("#encoder-state", "data-mode");
    assert.equal(report.encoder, useWorker ? "separate" : null);
    assert(await desk.isDisabled("#separate-jpeg"));
    assert.equal(steady.output.state, "live", JSON.stringify(report.delivery.output));
    assert(steady.largest_jpeg_bytes > 0 && steady.largest_jpeg_bytes <= steady.jpeg_limit_bytes);
    assert(Math.max(...Object.values(report.jpegByScene)) >= steady.largest_jpeg_bytes);
    const interval = steady.output.last_interval;
    assert(interval.end_frame > ready.output.frames);
    assert.equal(interval.fresh + interval.held + interval.slate, interval.seconds * steady.output.fps);
    assert(steady.output.silent_blocks > 0);
    assert.equal(steady.output.slate_frames, 0, "Unexpected colour bars in the programme");
    assert(steady.output.max_silent_ms > 3500, "Console did not detect the interruption");
    assert.equal(steady.viewers, 1);
    const rolled = await desk.request.get(origin + links.tv);
    assert.equal(rolled.status(), 200);
    const sequence = (await rolled.text()).match(/#EXT-X-MEDIA-SEQUENCE:(\d+)/);
    assert(sequence, "The live playlist has no media sequence");
    report.mediaSequence = Number(sequence[1]);
    assert(report.mediaSequence > 0);
    const watching = await checkReturn(desk, steady.output);
    assert.equal(await command("revoke"), "revoked");
    assert.equal((await desk.request.get(origin + links.tv)).status(), 404);
    assert.equal((await desk.request.get(origin + links.radio)).status(), 404);
    await desk.waitForSelector("#hls-state[data-state=revoked]");
    assert(await desk.isHidden("#hls-interval"));
    assert(await inputPanel.isHidden());
    assert(await stereoMonitor.evaluate(el => [...el.querySelectorAll("meter")].every(m => m.value === m.min)
      && !el.querySelector("#low-history").textContent && !el.querySelector("#low-input").textContent));
    assert(await desk.isHidden("#return-feed"));
    await released(watching);
    assert(await monitor.isVisible("#studio-screen"));
    // The revoke response can arrive before the next JPEG even at
    // 24 fps. Observe two new browser paints and the first one's ACK.
    const painted = await monitor.evaluate(() => window.monitorPictures);
    await monitor.waitForFunction(n => window.monitorPictures >= n + 2, painted);
    const retiring = await readStatus();
    const postRevoke = retiring.transmission;
    assert(retiring.publisher && retiring.publisher === joins[1]);
    report.acksAfterRevoke = postRevoke.painted - steady.painted;
    assert(report.acksAfterRevoke > 0);
    assert.equal(postRevoke.output.state, "revoked");
    assert.equal(postRevoke.output.stereo_input, undefined);
    await stopOnFirstPicture();
    report.joins = joins.length;
    assert.equal(report.joins, 2);
    // A publisher close can still be in flight when the console receives
    // the previous owner's status. Deliver that actual response once.
    let staleStatus = false;
    await desk.route("**/studio/status?*", route => {
      staleStatus = true;
      return route.fulfill({ json: retiring });
    }, { times: 1 });
    await desk.click("#toggle");
    await desk.waitForSelector("body:not([data-engaged]) #toggle:disabled");
    assert(staleStatus);
    assert(await desk.isHidden("#encoder-state"));
    assert(await desk.isHidden("#silences"));
    assert.equal(await desk.locator("#silence-list li").count(), 0);
    assert.equal(await desk.getAttribute("#silence-save", "href"), null);
    assert(!(await desk.isChecked("#separate-jpeg")));
    await desk.waitForSelector("#toggle:enabled");
    assert(await desk.isHidden("#silences"));
    // On an abnormal close the picture clears before the old owner is
    // confirmed gone. Even the retry must stay bound to that publisher.
    await monitor.waitForSelector("#studio-watch[aria-pressed=false]");
    assert(await monitor.isHidden("#studio-screen"));
    report.shutdownRetries = joins.length - report.joins;
    assert(joins.slice(report.joins).every(token => token === retiring.publisher));
    report.retiredStatusCleared = staleStatus;
    if (stereo) {
      // Replay the two measured levels around a speech pause, with no
      // publisher connected. Count changes to the announcement itself.
      const reader = await open(origin, 390);
      await reader.route("**/studio/console.js", route => route.fulfill({ contentType: "text/javascript", body: "" }));
      await reader.goto(origin + "/studio?ch=main");
      const trace = await reader.evaluate(async ({ output, fail }) => {
        const { outputMonitor } = await import("/studio/monitor.mjs");
        const display = outputMonitor((en, ko) => ko);
        const banner = document.getElementById("low-input");
        const observer = new MutationObserver(() => {});
        observer.observe(banner, { childList: true, subtree: true, characterData: true });
        const quiet = { ...fail, low: null, low_before_pause: undefined, peak_dbfs: [null, -60.2, -66.2] };
        const pause = { ...quiet, low_before_pause: fail.low };
        const ok = output.stereo_input, feed = output.playlists.radio;
        let end = fail.end_frame;
        function show(peaks, sound = "air", radio = feed, windows = 1) {
          end += output.fps / 2 * windows;
          const stereo_input = { ...peaks, end_frame: end };
          display.show({ accepted: 1, skipped: 0, painted: 1, last_paint_ms: null,
            output: { ...output, stereo_input, sound, playlists: { ...output.playlists, radio } } });
          return [!!banner.textContent, observer.takeRecords().length > 0];
        }
        const rows = [
          show(fail), show(pause), show(pause, "air", feed, 3), show(fail), show(ok),
          // A healthy interval may have gone by between two quiet reads.
          show(fail), show(quiet, "unapproved"), show(fail), show(quiet, "air", feed, 3),
          show(fail), show(quiet, "air", feed + "?other"),
        ];
        observer.disconnect();
        return rows;
      }, { output: ready.output, fail: {
        ...report.rightLow.live, low: report.rightLow.live.last_low.input, peak_dbfs: report.rightLow.levels,
      } });
      const on = [true, true], off = [false, true], held = [true, false];
      assert.deepEqual(trace, [on, held, held, held, off, on, off, on, off, on, off]);
      report.warningChanges = trace;
      await reader.close();
    }
    // A listener can press while the next channel's first on-air
    // response is still in flight. Release after that response is drawn.
    let showCinema;
    holdCinema = new Promise(resolve => { showCinema = resolve; });
    try {
      await publicPage.click("#channels button[aria-pressed=false]");
      await publicPage.waitForURL(url => url.searchParams.get("ch") === "cinema");
      await publicPage.waitForSelector("#studio-screen", { state: "hidden" });
      const visual = publicPage.locator("#air-screen[aria-pressed=false]");
      await visual.scrollIntoViewIfNeeded();
      assert.equal(await publicPage.getAttribute("#studio-screen", "aria-label"), null);
      const box = await visual.boundingBox();
      assert(box);
      await publicPage.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
      await publicPage.mouse.down();
      showCinema();
      await publicPage.waitForSelector("#live-pill.is-waiting");
    } finally {
      holdCinema = null;
      showCinema();
      await publicPage.mouse.up();
    }
    await publicPage.waitForSelector("#studio-screen[aria-label]:visible");
    report.newChannel = await publicPage.getAttribute("#studio-screen", "aria-label");
    assert(report.newChannel.includes("Cinema Wave") && !report.newChannel.includes("지금은 보이는 라디오"));
    await capture(publicPage, "visual-standby-receiver");
    await publicPage.focus("#air-screen");
    assert.equal(await command("stage"), "stage");
    await publicPage.waitForSelector("#stage-jump:visible");
    await publicPage.waitForSelector("#studio-screen", { state: "hidden" });
    report.stage = await publicPage.locator("#stage-image").evaluate(img => ({
      width: img.naturalWidth, height: img.naturalHeight, top: img.getBoundingClientRect().top + scrollY,
    }));
    report.stage.focus = await publicPage.evaluate(() => document.activeElement?.id);
    assert.equal(report.stage.focus, "stage-jump");
    assert.equal(report.stage.width, 320);
    assert.equal(report.stage.height, 180);
    assert(report.stage.top < 200);
    assert.equal(await publicPage.getAttribute("#picture-fullscreen", "aria-controls"), "broadcast-stage");
    await capture(publicPage, "visual-stage-receiver");
    if (report.fullscreen) {
      await publicPage.click("#picture-fullscreen");
      await publicPage.waitForFunction(() => document.fullscreenElement?.id === "broadcast-stage");
    }
    // Hold the next response until the page has observed the src change
    // and painted with the new image still in flight.
    let release;
    holdStage = new Promise(resolve => { release = resolve; });
    const duringCut = () => publicPage.evaluate(() => ({
      auto: !document.getElementById("studio-screen").hidden,
      stage: !document.getElementById("stage-jump").hidden,
      fullscreen: document.fullscreenElement?.id === "broadcast-stage",
    }));
    try {
      const request = publicPage.waitForRequest("**/media/*");
      assert.equal(await command("next-card"), "next-card");
      await request;
      await publicPage.waitForFunction(() => !document.getElementById("stage-image").complete);
      await publicPage.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));
      report.stage.pending = await duringCut();
      assert.deepEqual(report.stage.pending, { auto: false, stage: true, fullscreen: !!report.fullscreen });
    } finally {
      holdStage = null;
      release();
    }
    await publicPage.waitForFunction(() => document.getElementById("stage-image").naturalWidth === 640);
    report.stage.loaded = await duringCut();
    assert.deepEqual(report.stage.loaded, report.stage.pending);
    await publicPage.screenshot({ path: path.join(screens, "visual-stage-cut.png") });
    if (!report.fullscreen) await publicPage.focus("#stage-jump");
    assert.equal(await command("clear"), "clear");
    await publicPage.waitForSelector("#broadcast-stage", { state: "hidden" });
    await publicPage.waitForFunction(() => !document.fullscreenElement);
    await publicPage.waitForSelector("#studio-screen[aria-label]:visible");
    assert.equal(await publicPage.getAttribute("#picture-fullscreen", "aria-controls"), "studio-screen");
    // A keyboard operator waiting for the next segment must keep focus
    // without accidentally measuring an item that just expired.
    const checks = [];
    desk.on("request", request => {
      if (new URL(request.url()).pathname === "/studio/signal") checks.push(request.url());
    });
    assert.equal(await command("input-end"), "input-end");
    await desk.waitForSelector("#sample:visible");
    await desk.focus("#sample");
    let refresh;
    holdStatus = new Promise(resolve => { refresh = resolve; });
    const focused = () => desk.evaluate(() => document.activeElement?.id);
    try {
      await desk.waitForSelector("#sample[aria-disabled=true]");
      assert.equal(await focused(), "sample");
      await desk.keyboard.press("Enter");
      assert.equal(await command("input-next"), "input-next");
    } finally {
      holdStatus = null;
      refresh();
    }
    await desk.waitForSelector("#sample:not([aria-disabled])");
    assert.equal(await focused(), "sample");
    assert.equal(checks.length, 0);
    const newInput = desk.waitForResponse(origin + "/studio/signal?ch=main");
    await desk.keyboard.press("Enter");
    report.afterInputCut = await (await newInput).json();
    assert.equal(report.afterInputCut.sound, "air");
    assert.equal(report.afterInputCut.segment, (await readStatus()).programme.segment);
    assert.equal(checks.length, 1);
    await desk.waitForSelector("#sample-result[data-signal]:visible");
    await capture(desk, "new-input");
    const offline = await browser.newContext({ locale: "ko-KR", viewport: { width: 1240, height: 1100 } });
    contexts.push(offline);
    offline.setDefaultTimeout(8000);
    // WebKit's offline emulation also refuses file: navigation.
    // Deny the network at the context boundary while keeping the real
    // file URLs and the browser's local media decoder.
    const network = [];
    await offline.route(/^https?:\/\//, route => {
      network.push(route.request().url());
      return route.abort();
    });
    await offline.routeWebSocket(/.*/, socket => {
      network.push(socket.url());
      return socket.close();
    });
    const review = await offline.newPage();
    review.on("pageerror", error => report.errors.push(error.message));
    await review.goto(pathToFileURL(path.resolve(screens, "recording/index.html")).href);
    const marks = review.locator(".events").first().getByRole("button", { name: /무음/ });
    await marks.nth(1).waitFor();
    await review.waitForFunction(() => {
      const video = document.getElementById("tv");
      return video.readyState > 0 || !!video.error;
    });
    report.offline = await review.locator("#tv").evaluate(video => ({ canPlay: video.readyState > 0 }));
    await marks.first().click();
    const saved = JSON.parse(await fs.readFile(path.join(screens, "recording/measurement.json"), "utf8"));
    const start = saved.tv.intervals_s.silence[0][0];
    const detail = review.locator("#overlap");
    assert(await detail.isVisible());
    assert.equal(await marks.first().getAttribute("aria-current"), "true");
    for (const entry of [denied, lost]) {
      const row = saved.input_silence.intervals.find(item => item.start_frame === entry.start_frame);
      assert(row && row.end_frame === entry.end_frame && row.state === entry.state);
      for (const key of ["tv", "radio"]) {
        const hits = saved.input_overlaps[key].flat().filter(m => m.number === row.number);
        assert(hits.length && hits.every(hit => hit.state === entry.state && hit.to_sample > hit.from_sample));
      }
    }
    const position = await review.locator("#tv").evaluate(el => el.currentTime);
    assert(Math.abs(position - Math.max(0, start - .5)) < .1);
    if (report.offline.canPlay) {
      await review.locator("#tv").evaluate(video => video.play());
      await review.waitForFunction(at => document.getElementById("tv").currentTime > at, start);
      report.offline.played = await review.locator("#tv").evaluate(video => {
        video.pause();
        return video.currentTime;
      });
      await review.waitForFunction(() => {
        const audio = document.getElementById("radio");
        return audio.readyState > 0 || !!audio.error;
      });
      if (await review.locator("#radio").evaluate(audio => !audio.error)) {
        for (const [from, to, time] of [["tv", "radio", 3.75], ["radio", "tv", 10.25]]) {
          await review.locator("#" + from).evaluate(async (player, at) => {
            player.muted = true;
            player.currentTime = at;
            await player.play();
          }, time);
          await review.waitForFunction(([id, at]) => document.getElementById(id).currentTime > at + .1, [from, time]);
          await review.click("#to-" + to);
          await review.waitForFunction(() => {
            const [a, b] = [document.getElementById("tv"), document.getElementById("radio")];
            return a.paused && b.paused && !a.seeking && !b.seeking && Math.abs(a.currentTime - b.currentTime) < .1;
          });
          report.offline[to] = await review.locator("#" + to).evaluate(player => player.currentTime);
          assert(report.offline[to] > time);
        }
      }
    }
    await marks.nth(1).click();
    assert.equal(await marks.nth(1).getAttribute("aria-current"), "true");
    assert.equal(await marks.first().getAttribute("aria-current"), "false");
    const playhead = await review.locator("#tv").evaluate(video => video.currentTime);
    assert(Math.abs(playhead + .5 - saved.tv.intervals_s.silence[1][0]) < .1);
    await capture(review, "offline");
    await review.setViewportSize({ width: 320, height: 640 });
    const audioMarks = review.locator(".events").last().getByRole("button", { name: /무음/ });
    await audioMarks.first().click();
    assert.equal(await audioMarks.first().getAttribute("aria-current"), "true");
    assert.equal(await marks.nth(1).getAttribute("aria-current"), "false");
    assert(await review.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await capture(review, "offline-mobile");
    // A criterion that rejects this recording must point to the actual
    // worst interval in the selected player, including on a narrow screen.
    await review.goto(pathToFileURL(path.resolve(screens, "limits/index.html")).href);
    const policy = review.locator("#programme-limits");
    assert(await policy.evaluate(el => el.open));
    await review.waitForFunction(() => ["tv", "radio"].every(id => {
      const player = document.getElementById(id);
      return player.readyState > 0 || !!player.error;
    }));
    report.offline.limits = [];
    for (const [index, key] of ["tv", "radio"].entries()) {
      await policy.getByRole("button", { name: / · 무음 구간으로 이동$/ }).nth(index).click();
      await review.waitForFunction(id => {
        const player = document.getElementById(id);
        return !player.seeking || !!player.error;
      }, key);
      const playback = await review.locator("#" + key).evaluate(el => ({
        paused: el.paused, seconds: el.currentTime, playable: !el.error,
      }));
      assert(playback.paused);
      if (playback.playable) assert(Math.abs(playback.seconds + .5 - saved[key].intervals_s.silence[0][0]) < .1);
      report.offline.limits.push({ key, ...playback });
    }
    assert(await review.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    const inspected = JSON.parse(await fs.readFile(path.join(screens, "limits/measurement.json"), "utf8"));
    report.offline.channelChecks = [];
    const channelChecks = inspected.programme_check.measurements.filter(row => row.metric !== "silence");
    for (const reading of channelChecks) {
      const name = reading.stream === "tv" ? "영상과 소리" : "소리 전용";
      const kind = { mono_silence: "단일 채널 무음", left_silence: "왼쪽 무음", right_silence: "오른쪽 무음",
        mono_loss_db: "모노 합산 손실" }[reading.metric];
      assert(kind);
      if (!reading.interval_s) {
        assert.equal(reading.reason, "mono");
        assert(await policy.getByText("원본이 단일 채널", { exact: false }).first().isVisible());
        continue;
      }
      await policy.getByRole("button", { name: name + " · " + kind + " 구간으로 이동", exact: true }).click();
      await review.waitForFunction(id => {
        const player = document.getElementById(id);
        return !player.seeking || !!player.error;
      }, reading.stream);
      const point = await review.locator("#" + reading.stream).evaluate(p => ({
        seconds: p.currentTime, playable: !p.error, focused: document.activeElement === p,
        paused: Array.from(document.querySelectorAll("video,audio")).every(v => v.paused),
      }));
      assert(point.paused && point.focused);
      if (point.playable) assert(Math.abs(point.seconds - Math.max(0, reading.interval_s[0] - .5)) < .1);
      report.offline.channelChecks.push({ metric: reading.metric, key: reading.stream, ...point });
    }
    assert(await review.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await capture(review, "limits-mobile");
    await review.setViewportSize({ width: 1240, height: 1100 });
    await capture(review, "limits");
    await review.setViewportSize({ width: 320, height: 640 });
    await review.goto(pathToFileURL(path.resolve(screens, "rolling/index.html")).href);
    const later = JSON.parse(await fs.readFile(path.join(screens, "rolling/measurement.json"), "utf8"));
    assert.equal(later.audio_comparison.method, "aac_overlap");
    const tvStart = Number(later.tv.streams.find(s => s.codec_type === "audio").start_time);
    const radioStart = 1024 / 48000 + Number(later.radio.streams[0].start_time);
    const shift = radioStart - tvStart;
    await review.waitForFunction(() => ["tv", "radio"].every(id => {
      const player = document.getElementById(id);
      return player.readyState > 0 || !!player.error;
    }));
    report.offline.rolling = [];
    if (await review.isEnabled("#to-radio")) {
      const last = (later.audio_comparison.common_packets * 1024 - 1) / 48000;
      const moves = [
        ["tv", "radio", 2, 2, 2 + shift],
        ["radio", "tv", 3, 3, 3 - shift],
        ["radio", "tv", 0, radioStart, tvStart],
      ];
      if (later.audio_comparison.tv_tail_packets) {
        moves.push(["tv", "radio", tvStart + last + 512 / 48000, tvStart + last, radioStart + last]);
      }
      for (const [from, to, at, source, target] of moves) {
        await review.locator("#" + from).evaluate((el, time) => { el.currentTime = time; }, at);
        await review.waitForFunction(id => !document.getElementById(id).seeking, from);
        await review.click("#to-" + to);
        await review.waitForFunction(() => [...document.querySelectorAll("video, audio")].every(el => !el.seeking && el.paused));
        const [position, observed] = await review.evaluate(ids => ids.map(id => document.getElementById(id).currentTime), [from, to]);
        const receipt = { from, at, source, position, target, observed };
        report.offline.rolling.push(receipt);
        assert(Math.abs(position - source) < .003 && Math.abs(observed - target) < .003, JSON.stringify(receipt));
      }
    }
    await capture(review, "rolling-mobile");
    assert(await review.isHidden("#publisher-warning"));
    // The --links run also records two files with identical audio after
    // a failed final status check. Make that visible before either player.
    if ((await fs.readdir(screens)).includes("mixed-output")) {
      report.offline.publishers = [];
      for (const owner of ["unavailable", "changed"]) {
        const folder = "publisher-" + owner;
        await review.goto(pathToFileURL(path.resolve(screens, folder, "index.html")).href);
        const warning = await review.locator("#publisher-warning").boundingBox();
        const player = await review.locator("#tv").boundingBox();
        assert(warning && player && warning.y + warning.height <= player.y);
        assert(await review.isVisible("#comparison[data-match=false]"));
        const status = await review.locator("#metrics").evaluate(el => JSON.parse(el.textContent));
        assert.equal(status.publisher_check, owner);
        assert(status.audio_match && !status.capture_verified);
        report.offline.publishers.push({ owner, warning, player });
        await capture(review, folder + "-mobile");
      }
    }
    report.offline.network = network;
    assert.deepEqual(network, []);
    assert.deepEqual(report.errors, []);
    assert.deepEqual(report.devices, []);
    assert.deepEqual(report.writes, []);
    assert.deepEqual(report.privateRequests, []);
    console.log(JSON.stringify(report));
  } catch (error) {
    console.error("Aircheck failed", error, report, await readStatus(), await publicPage.evaluate(() => ({
      signal: window.signal?.(1000, true), state: window.bus?.context?.state, starts: window.starts,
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
