// Use the existing studio browser. The test driver, outside the app, is the
// only process allowed to advance the temporary station.
const assert = require("node:assert/strict");
const readline = require("node:readline");
const { examinePicture, mixLayers, checkScreenLinks } = require("./radio_compositor.cjs");

// Build the reference colours once. The poll itself must be synchronous:
// a promise is truthy even when it will resolve to false.
async function preparePictures(page) {
  await page.evaluate(async () => {
    const { booth } = await import("/studio/auto/booth.mjs");
    const { paintFrame, plain } = await import("/studio/layers.mjs");
    const small = document.createElement("canvas");
    small.width = 24;
    small.height = 6;
    const pen = small.getContext("2d", { willReadFrequently: true });
    function sample(surface) {
      // The crop excludes text, so changing the title alone cannot pass.
      const scale = surface.width / 960;
      pen.drawImage(surface, 0, 88 * scale, surface.width, 180 * scale, 0, 0, small.width, small.height);
      return pen.getImageData(0, 0, small.width, small.height).data;
    }
    const reference = document.createElement("canvas");
    reference.width = 480;
    reference.height = 270;
    const samples = Object.entries({ booth, vinyl: "vinyl", rain: "rain", tide: "tide" }).map(([name, scene]) => {
      paintFrame(reference.getContext("2d"), { plate: scene }, { seconds: 0 }, plain, true);
      return { name, pixels: sample(reference) };
    });
    window.closestPlate = canvas => {
      const current = sample(canvas);
      if (!current.some((v, i) => i % 4 !== 3 && v)) return null;
      const distances = samples.map(({ name, pixels }) => ({
        name, distance: pixels.reduce((sum, p, i) => sum + Math.abs(p - current[i]), 0),
      }));
      return distances.sort((a, b) => a.distance - b.distance)[0].name;
    };
  });
}

async function picture(page, id, expected, title) {
  const matched = await page.waitForFunction(([id, expected, title]) => {
    const canvas = document.getElementById(id);
    return canvas.getAttribute("aria-label")?.includes(title) && window.closestPlate(canvas) === expected;
  }, [id, expected, title], { polling: 120 });
  assert.equal(await matched.jsonValue(), true);
  await matched.dispose();
}

// Decode real JPEGs from the station. Require a *new* frame after each
// transition, so an unchanged canvas on a dead connection cannot pass.
async function watch(page) {
  await page.evaluate(examinePicture);
  await page.evaluate(() => {
    const target = new URL("/studio/watch?ch=main", location.origin);
    target.protocol = "ws:";
    const socket = new WebSocket(target);
    const canvas = document.createElement("canvas");
    canvas.width = 480;
    canvas.height = 270;
    const pen = canvas.getContext("2d");
    const received = { count: 0 };
    window.received = received;
    socket.onmessage = async event => {
      const frame = await createImageBitmap(event.data);
      pen.drawImage(frame, 0, 0, canvas.width, canvas.height);
      frame.close();
      received.plate = window.closestPlate(canvas);
      received.layers = window.examinePicture(canvas);
      received.count++;
      if (socket.readyState === WebSocket.OPEN) socket.send("shown");
    };
    socket.onclose = () => { received.closed = true; };
  });
  return async expected => {
    const before = await page.evaluate(() => window.received.count);
    await page.waitForFunction(([count, plate]) => !window.received.closed
      && window.received.count > count && window.received.plate === plate, [before, expected]);
  };
}

// Let the clock reach a programme boundary while the next status read is
// pending. The console must clear all previous credits without that reply.
async function delayedCut(desk, origin) {
  const page = await desk.newPage();
  const release = Promise.withResolvers();
  let first = true;
  try {
    await page.emulateMedia({ reducedMotion: "reduce" });
    await page.route("**/studio/status?*", async route => {
      if (!first) {
        await release.promise;
        return route.abort();
      }
      first = false;
      const response = await route.fetch();
      const data = await response.json();
      data.programme.until = data.programme.now + 2;
      await route.fulfill({ response, json: data });
    });
    await page.goto(origin + "/studio?ch=main");
    await page.waitForSelector("#air-state[data-live]");
    const title = "다음 정류장, 바다";
    assert((await page.textContent("#now")).includes(title));
    assert(await page.textContent("#host"));
    await page.waitForFunction(previous => {
      const label = document.getElementById("preview").getAttribute("aria-label");
      return label && !label.includes(previous);
    }, title);
    assert.equal(await page.textContent("#host"), "");
    assert.equal(await page.textContent("#now"), "");
    assert.equal(await page.getAttribute("#air-state", "data-live"), null);
  } finally {
    release.resolve();
    await page.close();
  }
}

module.exports = async function autoScenes({ browser, origin, capture }) {
  const pipe = readline.createInterface({ input: process.stdin });
  const replies = pipe[Symbol.asyncIterator]();
  async function advance(step) {
    process.stdout.write(step + "\n");
    const reply = await replies.next();
    assert.equal(reply.value, step);
  }
  const errors = [], writes = [], sockets = [], media = [];
  const desk = await browser.newContext({
    locale: "ko-KR", viewport: { width: 1920, height: 1080 }, serviceWorkers: "block",
  });
  desk.setDefaultTimeout(15000);
  desk.on("page", page => {
    page.on("pageerror", error => errors.push(error.message));
    page.on("websocket", socket => sockets.push(new URL(socket.url()).pathname));
  });
  await desk.addInitScript(() => {
    if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices, "getUserMedia", {
      value() { throw new Error("Studio requested a device"); },
    });
  });
  let failure = null;
  let reads = 0;
  await desk.route("**/*", route => {
    const request = route.request();
    const url = new URL(request.url());
    if (request.resourceType() === "media") media.push(url.pathname);
    if (url.origin !== origin || request.method() !== "GET") {
      writes.push(request.method() + " " + url.pathname);
      return route.abort();
    }
    if (url.pathname === "/studio/program/now") {
      reads++;
      if (failure) return route.fulfill({ status: failure });
    }
    return route.continue();
  });
  const page = await desk.newPage();
  let output;
  try {
    await page.goto(origin + "/studio?ch=main");
    const track = "비가 그친 뒤의 산책", voice = "오늘 밤, 당신의 이야기";
    await preparePictures(page);
    await page.click("#auto-toggle");
    await picture(page, "preview", "vinyl", track);
    await page.setViewportSize({ width: 320, height: 568 });
    await capture(page, "auto-narrow");
    await page.setViewportSize({ width: 1440, height: 1050 });
    await capture(page, "auto-music");
    const opened = desk.waitForEvent("page");
    await page.click("#program-screen");
    output = await opened;
    await output.waitForSelector("#picture[aria-label]");
    assert.equal(new URL(output.url()).searchParams.get("ch"), "main");
    assert.equal(await output.locator("button, a, select, audio, video").count(), 0);
    assert.deepEqual(await output.locator("#picture").evaluate(c => [c.width, c.height]), [1920, 1080]);
    await preparePictures(output);
    await picture(output, "picture", "vinyl", track);
    await capture(output, "program-music");
    assert.deepEqual(sockets, []);

    await page.bringToFront();
    // Press across a real station refresh. A replaced button label can
    // swallow the release in WebKit even though the control remains enabled.
    await page.locator("#toggle").hover();
    await page.mouse.down();
    const refresh = await page.waitForResponse(r => new URL(r.url()).pathname === "/studio/status");
    await refresh.finished();
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    await page.mouse.up();
    await page.waitForSelector("body[data-sending]");
    await picture(page, "output", "vinyl", track);
    const received = await watch(page);
    await received("vinyl");
    const layered = await mixLayers({ desk, page, capture, received, track });
    await page.click("#auto-toggle");
    await picture(page, "preview", "rain", track);
    await page.waitForSelector("#take:visible");
    await picture(page, "output", "vinyl", track);
    await advance("voice");
    await picture(page, "output", "booth", voice);
    await picture(page, "preview", "rain", voice);
    await received("booth");
    await capture(page, "auto-manual-preview");
    await page.click("#take");
    await picture(page, "output", "rain", voice);
    await received("rain");
    // Only the booth uses roundRect. A failed automatic preview must not
    // stop the manual sender or let the broken plate go to air.
    await page.evaluate(() => {
      window.restoreRoundRect = CanvasRenderingContext2D.prototype.roundRect;
      CanvasRenderingContext2D.prototype.roundRect = () => { throw new Error("Failed plate"); };
    });
    await page.click("#auto-toggle");
    await page.waitForSelector("#preview-error:visible");
    assert(await page.isDisabled("#take"));
    assert(await page.isDisabled("#record"));
    await received("rain");
    await page.evaluate(() => { CanvasRenderingContext2D.prototype.roundRect = window.restoreRoundRect; });
    await page.click("[data-scene=rain]");
    await page.click("#auto-toggle");
    await picture(page, "preview", "booth", voice);
    await page.click("#take");
    await picture(page, "output", "booth", voice);
    await received("booth");
    await capture(page, "auto-studio");
    await page.setViewportSize({ width: 390, height: 844 });
    await capture(page, "auto-mobile");
    await page.selectOption("#channel", "cinema");
    await page.waitForSelector("#toggle:enabled");
    assert.equal(new URL(await page.locator("#program-screen").evaluate(el => el.href)).searchParams.get("ch"), "cinema");
    await page.close();

    await layered.verifyAfterClose(voice);
    await output.bringToFront();
    await picture(output, "picture", "booth", voice);
    await capture(output, "program-voice");
    // Force a failed read while the speech title is visible. No stale picture
    // is kept and recovery needs neither the console nor a manual reconnect.
    failure = 503;
    await output.waitForSelector("#notice:visible");
    assert.equal(await output.getAttribute("#picture", "aria-label"), null);
    assert.equal(await output.evaluate(() => {
      const c = document.getElementById("picture");
      const data = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
      return data.some((v, i) => i % 4 !== 3 && v);
    }), false);
    await advance("next");
    failure = null;
    await picture(output, "picture", "vinyl", "다음 정류장, 바다");
    await capture(output, "program-after-close");
    // Closing the optional routes must release the subscription. If the
    // retry timer is still armed, the next call during the manual test fails.
    failure = 404;
    await output.waitForSelector("#notice:visible");
    const disconnectedAt = reads;
    await output.evaluate(() => window.dispatchEvent(new Event("pageshow")));
    assert.equal(await output.getAttribute("#picture", "aria-label"), null);

    // A broken module download cannot own the preview or prevent publishing.
    const manual = await desk.newPage();
    await manual.route("**/studio/auto/director.mjs", route => route.abort());
    await manual.route("**/studio/wave.mjs", route => route.abort());
    await manual.goto(origin + "/studio?ch=main");
    await manual.waitForSelector("#auto-toggle:visible:disabled");
    assert.equal(await manual.isVisible("#program-screen"), false);
    await manual.click("[data-layer=background]");
    assert(await manual.isVisible("#program-screen"));
    await manual.click("#restore-layers");
    await manual.click("[data-scene=tide]");
    await manual.click("#toggle");
    await manual.waitForSelector("body[data-sending]");
    await preparePictures(manual);
    await picture(manual, "output", "tide", "다음 정류장, 바다");
    assert.equal(await manual.locator("[data-layer=wave]").count(), 0);
    await manual.click("#toggle");
    await manual.waitForSelector("body:not([data-engaged])");
    await manual.unroute("**/studio/auto/director.mjs");
    await manual.route("**/studio/status?*", async route => {
      const response = await route.fetch();
      const data = await response.json();
      data.programme.kind = "unknown";
      await route.fulfill({ response, json: data });
    });
    await manual.reload();
    await manual.click("#auto-toggle");
    await manual.waitForSelector("#preview-error:visible");
    assert(await manual.isDisabled("#toggle"));
    assert(await manual.isDisabled("#record"));
    await manual.click("[data-layer=background]");
    await manual.click("[data-layer=captions]");
    await manual.evaluate(examinePicture);
    assert.equal(await manual.evaluate(() => window.examinePicture(document.getElementById("preview"))), "logo");
    assert(await manual.isEnabled("#toggle"));
    await manual.click("#restore-layers");
    await manual.waitForSelector("#preview-error:visible");
    await manual.click("[data-scene=rain]");
    await manual.waitForSelector("#toggle:enabled");
    await manual.close();
    assert.equal(reads, disconnectedAt);
    const small = await desk.newPage();
    await small.setViewportSize({ width: 320, height: 568 });
    await small.route("**/studio/auto/director.mjs", route => route.abort(), { times: 1 });
    failure = null;
    await small.goto(output.url());
    await small.click("#notice a");
    await small.waitForSelector("#picture[aria-label]");
    await preparePictures(small);
    await picture(small, "picture", "vinyl", "다음 정류장, 바다");
    await capture(small, "program-small");
    await small.close();
    await output.close();
    await checkScreenLinks({ desk, origin, reads: () => reads, preparePictures });
    await delayedCut(desk, origin);
    assert.deepEqual(sockets, ["/studio/publish", "/studio/watch", "/studio/publish"]);
    assert.deepEqual(writes, []);
    assert.deepEqual(media, []);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ layers: layered.report, cuts: ["track", "voice", "track"], recoveredWithoutDesk: true, manualWithoutModule: true,
      manualSurvivedPreviewFailure: true, recoveredModuleLoad: true,
      nativeScreen: [1920, 1080], sockets, writes, media, errors }));
  } catch (error) {
    console.error("Automatic studio failed", { errors, sockets, writes, media });
    for (const tab of desk.pages()) await capture(tab, "error-auto-" + (tab === output ? "picture" : "desk"));
    throw error;
  } finally {
    pipe.close();
    await desk.close();
  }
};
