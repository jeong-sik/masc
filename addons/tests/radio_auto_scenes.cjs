// Use the existing studio browser. The test driver, outside the app, is the
// only process allowed to advance the temporary station.
const assert = require("node:assert/strict");
const readline = require("node:readline");

// Compare colours across the illustration, above the title area. A button,
// caption or scene name changing without a canvas update is not a cut.
async function picture(page, id, expected) {
  await page.waitForFunction(async ([id, expected]) => {
    const canvas = document.getElementById(id);
    const { booth } = await import("/studio/auto/booth.mjs");
    const sample = surface => {
      const small = document.createElement("canvas");
      small.width = 24;
      small.height = 6;
      const pen = small.getContext("2d");
      const scale = surface.width / 960;
      pen.drawImage(surface, 0, 88 * scale, surface.width, 180 * scale, 0, 0, 24, 6);
      return Array.from(pen.getImageData(0, 0, 24, 6).data);
    };
    const pixels = sample(canvas);
    if (!pixels.some((v, i) => i % 4 !== 3 && v)) return false;
    const reference = document.createElement("canvas");
    reference.width = 480;
    reference.height = 270;
    const distances = Object.entries({ booth, vinyl: "vinyl", rain: "rain", tide: "tide" }).map(([name, scene]) => {
      RadioStudioArt.draw(reference.getContext("2d"), scene, 0);
      const distance = sample(reference).reduce((sum, p, i) => sum + Math.abs(p - pixels[i]), 0);
      return { name, distance };
    });
    return distances.sort((a, b) => a.distance - b.distance)[0].name === expected;
  }, [id, expected], { polling: 120 });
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
    locale: "ko-KR", viewport: { width: 1440, height: 1050 }, serviceWorkers: "block",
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
  let offline = false;
  await desk.route("**/*", route => {
    const request = route.request();
    const url = new URL(request.url());
    if (request.resourceType() === "media") media.push(url.pathname);
    if (url.origin !== origin || request.method() !== "GET") {
      writes.push(request.method() + " " + url.pathname);
      return route.abort();
    }
    if (offline && url.pathname === "/studio/program/now") return route.fulfill({ status: 503 });
    return route.continue();
  });
  const page = await desk.newPage();
  let output;
  try {
    await page.goto(origin + "/studio?ch=main");
    await page.click("#auto-toggle");
    await picture(page, "preview", "vinyl");
    await capture(page, "auto-music");
    const opened = desk.waitForEvent("page");
    await page.click("#program-screen");
    output = await opened;
    await output.setViewportSize({ width: 1920, height: 1080 });
    await output.waitForSelector("#picture[aria-label]");
    assert.equal(new URL(output.url()).searchParams.get("ch"), "main");
    assert.equal(await output.locator("button, a, select, audio, video").count(), 0);
    assert.deepEqual(await output.locator("#picture").evaluate(c => [c.width, c.height]), [1920, 1080]);
    await picture(output, "picture", "vinyl");
    await capture(output, "program-music");
    assert.deepEqual(sockets, []);

    await page.bringToFront();
    await page.click("#toggle");
    await page.waitForSelector("body[data-sending]");
    await picture(page, "output", "vinyl");
    await page.click("#auto-toggle");
    await picture(page, "preview", "rain");
    await page.waitForSelector("#take:visible");
    await picture(page, "output", "vinyl");
    await advance("voice");
    await picture(page, "output", "booth");
    await picture(page, "preview", "rain");
    await capture(page, "auto-manual-preview");
    await page.click("#take");
    await picture(page, "output", "rain");
    await page.click("#auto-toggle");
    await picture(page, "preview", "booth");
    await page.click("#take");
    await picture(page, "output", "booth");
    await capture(page, "auto-studio");
    await page.setViewportSize({ width: 390, height: 844 });
    await capture(page, "auto-mobile");
    await page.selectOption("#channel", "cinema");
    await page.waitForSelector("#toggle:enabled");
    assert.equal(new URL(await page.locator("#program-screen").evaluate(el => el.href)).searchParams.get("ch"), "cinema");
    await page.close();

    await output.bringToFront();
    await picture(output, "picture", "booth");
    await capture(output, "program-voice");
    // Force a failed read while the speech title is visible. No stale picture
    // is kept and recovery needs neither the console nor a manual reconnect.
    offline = true;
    await output.waitForSelector("#notice:visible");
    assert.equal(await output.getAttribute("#picture", "aria-label"), null);
    assert.equal(await output.evaluate(() => {
      const c = document.getElementById("picture");
      const data = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
      return data.some((v, i) => i % 4 !== 3 && v);
    }), false);
    await advance("next");
    offline = false;
    await picture(output, "picture", "vinyl");
    await output.waitForSelector("#picture[aria-label*='다음 정류장']");
    await capture(output, "program-after-close");
    await output.setViewportSize({ width: 320, height: 568 });
    await capture(output, "program-small");
    await output.close();
    assert.deepEqual(sockets, ["/studio/publish"]);
    assert.deepEqual(writes, []);
    assert.deepEqual(media, []);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ cuts: ["track", "voice", "track"], recoveredWithoutDesk: true,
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
