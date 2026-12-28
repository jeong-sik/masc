const assert = require("node:assert/strict");

// Measure light in the three disjoint parts of a picture with the background
// switched off. The same sampler sees the preview, decoded JPEGs and 1080p.
function examinePicture() {
  const sample = document.createElement("canvas");
  sample.width = 160;
  sample.height = 90;
  const pen = sample.getContext("2d", { willReadFrequently: true });
  window.examinePicture = canvas => {
    // The same sampler sees alternating preview and receiver frames. A
    // transparent source must not inherit light from the preceding sample.
    pen.clearRect(0, 0, sample.width, sample.height);
    pen.drawImage(canvas, 0, 0, sample.width, sample.height);
    const pixels = pen.getImageData(0, 0, sample.width, sample.height).data;
    const lit = (top, end) => {
      let bright = 0;
      for (let i = 4 * sample.width * top; i < 4 * sample.width * end; i += 4) {
        if (Math.max(pixels[i], pixels[i + 1], pixels[i + 2]) > 80) bright++;
      }
      return bright > 10;
    };
    return [lit(0, 16) && "logo", lit(20, 49) && "wave", lit(55, 88) && "captions"].filter(Boolean).join(",");
  };
}

async function assertBlank(canvas) {
  const lit = await canvas.evaluate(c => {
    const data = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
    return data.some((value, i) => i % 4 !== 3 && value !== 0);
  });
  assert.equal(lit, false, "A cleared canvas still contains lit pixels");
  assert.equal(await canvas.getAttribute("aria-label"), null);
}

async function picture(page, id, expected) {
  await page.waitForFunction(([id, expected]) =>
    window.examinePicture(document.getElementById(id)) === expected, [id, expected]);
}

// Hold one real JPEG at the encoder boundary. Inspect the very first send
// after the take, including the case where a slow viewer skips that frame.
async function cutWhileEncoding(page) {
  await page.evaluate(() => {
    const output = document.getElementById("output");
    const encode = output.toBlob;
    output.toBlob = (accept, ...args) => {
      delete output.toBlob;
      encode.call(output, jpeg => { window.held = { jpeg, accept }; }, ...args);
    };
  });
  await page.waitForFunction(() => !!window.held);
  await page.click("#take");
  await page.evaluate(() => {
    const send = WebSocket.prototype.send;
    WebSocket.prototype.send = function (payload) {
      if (payload instanceof Blob) {
        WebSocket.prototype.send = send;
        window.firstSent = payload;
      }
      return send.call(this, payload);
    };
    window.held.accept(window.held.jpeg);
  });
  await page.waitForFunction(() => !!window.firstSent);
  const pair = await page.evaluate(async () => {
    const samples = [];
    for (const jpeg of [window.held.jpeg, window.firstSent]) {
      const image = await createImageBitmap(jpeg);
      samples.push(window.examinePicture(image));
      image.close();
    }
    delete window.firstSent;
    delete window.held;
    return samples;
  });
  assert.deepEqual(pair, ["captions", "wave"]);
  return pair;
}

async function mixLayers({ desk, page, capture, received, track }) {
  const toggle = id => page.click("[data-layer=" + id + "]");
  const preview = layers => picture(page, "preview", layers);
  const report = { received: [] };
  async function incoming(layers) {
    const count = await page.evaluate(() => window.received.count);
    await page.waitForFunction(([count, layers]) =>
      !window.received.closed && window.received.count > count && window.received.layers === layers, [count, layers]);
    await picture(page, "output", layers);
    report.received.push(layers);
  }
  await toggle("captions");
  assert(!(await page.getAttribute("#preview", "aria-label")).includes(track));
  assert((await page.getAttribute("#output", "aria-label")).includes(track));
  await toggle("background");
  await preview("logo");
  await toggle("logo");
  await assertBlank(page.locator("#preview"));
  assert(await page.isVisible("#empty-layers"));
  assert.match(await page.textContent("#auto-current"), /레이어/);
  assert(await page.isDisabled("#record"));
  assert(await page.isDisabled("#take"));
  assert.equal(await page.getAttribute("#program-screen", "href"), null);
  await received("vinyl");
  report.emptyPreservedSender = true;

  // Check time dependence without using a recording or an audio device.
  await page.emulateMedia({ reducedMotion: "reduce" });
  const wave = page.locator("[data-layer=wave]");
  await wave.press("Space");
  await preview("wave");
  const stationary = await page.evaluate(() => {
    const still = document.getElementById("preview").toDataURL();
    window.still = still;
    return window.received.count;
  });
  await page.waitForFunction(count => window.received.count >= count + 3, stationary);
  assert(await page.evaluate(() => document.getElementById("preview").toDataURL() === window.still));
  await page.emulateMedia({ reducedMotion: "no-preference" });
  await page.waitForFunction(() => document.getElementById("preview").toDataURL() !== window.still);
  report.motion = true;
  await page.click("#take");
  await incoming("wave");
  await toggle("captions");
  await preview("wave,captions");
  await toggle("wave");
  await preview("captions");
  await incoming("wave");
  await page.click("#take");
  await incoming("captions");

  // Open a screen with a different mix from both the sender and the next
  // preview. A later console reset or channel change must not retune it.
  await toggle("wave");
  await toggle("captions");
  await preview("wave");
  report.cutDuringEncode = await cutWhileEncoding(page);
  await incoming("wave");
  await toggle("captions");
  await preview("wave,captions");
  const opened = desk.waitForEvent("page");
  await page.click("#program-screen");
  const screen = await opened;
  await screen.waitForSelector("#picture[aria-label]");
  await screen.evaluate(examinePicture);
  await picture(screen, "picture", "wave,captions");
  assert((await screen.getAttribute("#picture", "aria-label")).includes(track));
  await capture(screen, "layers-program");
  await page.bringToFront();
  await toggle("logo");
  await preview("logo,wave,captions");
  await page.click("#take");
  await incoming("logo,wave,captions");
  await page.setViewportSize({ width: 390, height: 844 });
  await capture(page, "layers-mobile");
  await page.setViewportSize({ width: 320, height: 568 });
  await capture(page, "layers-narrow");
  await page.setViewportSize({ width: 1440, height: 1050 });
  await capture(page, "layers-desk", { compact: true });
  await toggle("background");
  await capture(page, "layers-overlay");
  await toggle("background");
  assert.equal(await page.isVisible("#take"), false);
  await page.click("#restore-layers");
  await incoming("logo,wave,captions");
  await capture(page, "layers-split");
  await page.click("#take");
  await received("vinyl");
  assert(await page.isDisabled("#restore-layers"));
  return {
    report,
    async verifyAfterClose(voice) {
      await screen.bringToFront();
      await screen.waitForFunction(title =>
        document.getElementById("picture").getAttribute("aria-label")?.includes(title), voice);
      await picture(screen, "picture", "wave,captions");
      await capture(screen, "layers-after-close", { compact: true });
      report.independent = true;
      await screen.close();
    },
  };
}

async function checkScreenLinks({ desk, origin, reads, preparePictures }) {
  const screen = await desk.newPage();
  const url = origin + "/studio/program?ch=main";
  const before = reads();
  try {
    let invalidImports = 0;
    await screen.route("**/studio/wave.mjs", route => {
      invalidImports++;
      return route.abort();
    });
    for (const bad of ["", "logo,other", "captions,captions", "wave&layers=logo", "wave,other", "wave,wave"]) {
      await screen.goto(url + "&layers=" + bad);
      await screen.waitForSelector("#notice a", { state: "detached" });
      assert(await screen.isVisible("#notice"));
      assert.equal(await screen.getAttribute("#picture", "aria-label"), null);
    }
    await screen.unroute("**/studio/wave.mjs");
    assert.equal(invalidImports, 0);
    const empty = route => route.fulfill({ body: "", contentType: "application/javascript" });
    for (const broken of [route => route.abort(), empty]) {
      await screen.route("**/studio/wave.mjs", broken, { times: 1 });
      await screen.goto(url + "&layers=wave");
      await screen.getByRole("status").filter({ hasText: "빛 물결" }).waitFor();
      assert(await screen.isVisible("#notice a"));
      assert.equal(reads(), before);
    }
    await screen.click("#notice a");
    await screen.waitForSelector("#picture[aria-label]");
    await screen.evaluate(examinePicture);
    await picture(screen, "picture", "wave");
    assert(reads() > before);
    let directorRequests = 0;
    await screen.route("**/studio/auto/director.mjs", route => {
      directorRequests++;
      return route.abort();
    });
    await screen.goto(url + "&layers=logo");
    await screen.waitForSelector("#picture[aria-label]");
    await screen.evaluate(examinePicture);
    await picture(screen, "picture", "logo");
    assert.equal(directorRequests, 0);
    await screen.unroute("**/studio/auto/director.mjs");
    await screen.goto(url);
    await screen.waitForSelector("#picture[aria-label]");
    await preparePictures(screen);
    assert.equal(await screen.evaluate(() => window.closestPlate(document.getElementById("picture"))), "vinyl");
    assert((await screen.getAttribute("#picture", "aria-label")).includes("다음 정류장, 바다"));
  } finally {
    await screen.close();
  }
}

module.exports = { assertBlank, examinePicture, mixLayers, checkScreenLinks };
