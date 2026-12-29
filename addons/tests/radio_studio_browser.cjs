// Launched by radio_studio_browser.py. Only the disposable station is reachable.
const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const autoScenes = require("./radio_auto_scenes.cjs");
const { examinePicture } = require("./radio_compositor.cjs");
const dashboard = require("node:module").createRequire(path.resolve(__dirname, "../../dashboard/package.json"));
const { chromium, firefox, webkit } = dashboard("playwright");
const [origin, engine, screens, output] = process.argv.slice(2);

async function capture(page, name, { compact = false } = {}) {
  const widths = await page.evaluate(() => {
    const html = document.documentElement;
    const outside = Array.from(document.querySelectorAll("button, a, select, canvas"), el => {
      const rect = el.getBoundingClientRect();
      if (rect.width > 0 && (rect.x < -1 || rect.right > html.clientWidth + 1)) return el.id || el.outerHTML.slice(0, 65);
    }).filter(Boolean);
    return { page: html.scrollWidth, visible: html.clientWidth, outside };
  });
  if (screens) {
    await page.screenshot({ path: path.join(screens, name + ".png"), animations: "disabled", fullPage: !name.endsWith("receiver") });
    if (compact) {
      await page.screenshot({ path: path.join(screens, name + ".jpg"), quality: 78, animations: "disabled", fullPage: true });
    }
  }
  assert(widths.page <= widths.visible + 1, JSON.stringify(widths));
  assert.deepEqual(widths.outside, []);
}

// Compare actual frames. A clock that advances while painting a still picture
// must fail, as must a scene which changes while the playhead is stopped.
async function scenes(page) {
  const result = await page.evaluate(async () => {
    const { defaults, plain, paintFrame } = await import("/studio/layers.mjs");
    const canvas = document.createElement("canvas");
    const c = canvas.getContext("2d");
    const info = {
      station: "Studio", channel: "A", programme: "방송 테스트", tag: "ON AIR",
      title: "비가 그친 뒤, the long journey 🌧️ ".repeat(8),
      byline: "진행자 Guest ".repeat(20), progress: null,
    };
    const render = (look, t, words) => {
      paintFrame(c, { plate: look }, { seconds: t, labels: words }, words ? defaults : plain, false);
      return canvas.toDataURL();
    };
    const different = [];
    for (const width of [256, 960]) {
      canvas.width = width;
      canvas.height = width * 9 / 16;
      for (const look of ["rain", "tide", "vinyl"]) {
        const a = render(look, 1, null);
        const b = render(look, 2, null);
        const repeat = render(look, 1, null);
        const overlay = render(look, 1, info);
        if (a !== b && a === repeat && a !== overlay) different.push([look, width]);
      }
    }
    let refused = false;
    try { render("unknown", 0, null); } catch (error) { refused = error instanceof RangeError; }
    return { different, refused };
  });
  assert.equal(result.different.length, 6);
  assert.equal(result.refused, true);
  return result;
}

async function clip(page) {
  await page.evaluate(examinePicture);
  await page.click("[data-layer=wave]");
  await page.click("[data-layer=logo]");
  await page.click("[data-layer=background]");
  await page.click("#record");
  // Edit midway through the same recording, then decode both halves.
  const started = await page.evaluate(() => performance.now());
  await page.waitForFunction(start => performance.now() - start >= 5000, started);
  await page.click("[data-layer=captions]");
  assert.equal(await page.isVisible("#save"), false);
  await page.waitForSelector("#save:visible", { timeout: 25000 });
  const data = await page.evaluate(async () => {
    const url = document.getElementById("save").href;
    const video = document.createElement("video");
    video.muted = true;
    video.src = url;
    document.body.append(video);
    await video.play();
    const stream = video.captureStream();
    const frame = after => new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error("No decoded video frame")), 5000);
      video.requestVideoFrameCallback(function sample(_, meta) {
        if (meta.mediaTime < after) return video.requestVideoFrameCallback(sample);
        clearTimeout(timeout);
        const copy = document.createElement("canvas");
        copy.width = 160;
        copy.height = 90;
        copy.getContext("2d").drawImage(video, 0, 0, copy.width, copy.height);
        resolve({ mediaTime: meta.mediaTime, pixels: copy.toDataURL(), layers: window.examinePicture(copy) });
      });
    });
    const a = await frame(0.5);
    const b = await frame(2);
    const out = {
      w: video.videoWidth, h: video.videoHeight,
      audioTracks: stream.getAudioTracks().length, videoTracks: stream.getVideoTracks().length,
      advancing: b.mediaTime > a.mediaTime && b.pixels !== a.pixels,
      layers: [a.layers, b.layers],
    };
    // A live WebM need not carry a duration. Decode through the last picture
    // to catch exports that stopped immediately after the first few frames.
    video.playbackRate = 4;
    const last = await frame(7);
    out.layers.push(last.layers);
    if (!video.ended) await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error("Clip did not finish")), 15000);
      video.onended = () => { clearTimeout(timeout); resolve(); };
      video.onerror = () => { clearTimeout(timeout); reject(new Error("Clip could not be decoded")); };
    });
    out.seconds = video.currentTime;
    stream.getTracks().forEach(track => track.stop());
    video.pause();
    video.remove();
    return out;
  });
  assert.equal(data.audioTracks, 0);
  assert.equal(data.videoTracks, 1);
  assert.equal(data.w, 960);
  assert.equal(data.h, 540);
  assert.deepEqual(data.layers, ["wave,captions", "wave,captions", "wave"]);
  assert(data.advancing, JSON.stringify(data));
  assert(data.seconds >= 9 && data.seconds <= 11, JSON.stringify(data));
  const pending = page.waitForEvent("download");
  await page.click("#save");
  const download = await pending;
  assert.match(download.suggestedFilename(), /^radio-preview\.(mp4|webm)$/);
  assert.equal(await download.failure(), null);
  data.filename = download.suggestedFilename();
  data.bytes = (await fs.stat(await download.path())).size;
  assert(data.bytes > 0);
  if (screens) await download.saveAs(path.join(screens, data.filename));
  return data;
}

async function session(browser, width, height) {
  const errors = [], writes = [];
  async function newScreen() {
    const context = await browser.newContext({ viewport: { width, height }, locale: "ko-KR" });
    context.on("page", page => page.on("pageerror", e => errors.push(e.message)));
    await context.route("**/*", route => {
      const req = route.request();
      const url = new URL(req.url());
      if (url.origin !== origin) return route.abort();
      if (req.method() !== "GET" && req.method() !== "HEAD") {
        writes.push(url.pathname);
        return route.abort();
      }
      return route.continue();
    });
    await context.addInitScript(() => {
      window.deviceRequests = 0;
      if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices, "getUserMedia", {
        value: async () => { ++window.deviceRequests; throw new Error("No device in the studio"); },
      });
    });
    context.setDefaultTimeout(15000);
    return context;
  }

  const desk = await newScreen();
  const audience = await newScreen();
  const page = await desk.newPage();
  const receiver = await audience.newPage();
  const report = { width, height, errors, writes };
  try {
    await receiver.goto(origin + "/?ch=main", { waitUntil: "domcontentloaded" });
    await receiver.waitForSelector("#studio-link");
    assert.equal(await receiver.getAttribute("#studio-link", "href"), "/studio?ch=main");
    await receiver.click("#studio-watch");
    await receiver.waitForSelector("#studio-message:visible");
    await receiver.waitForFunction(() => document.querySelector("#studio-watch").getAttribute("aria-pressed") === "false");
    assert(!(await receiver.isVisible("#studio-screen")));

    await page.goto(origin + "/studio?ch=main", { waitUntil: "domcontentloaded" });
    await page.waitForSelector("#toggle:enabled");
    assert.equal(await page.inputValue("#channel"), "main");
    assert((await page.textContent("#now")).includes("비가 그친 뒤의 산책"));
    assert((await page.textContent("#up-next")).includes("다음 정류장, 바다"));
    await page.evaluate(() => document.fonts.ready);
    if (width === 1440) report.scenes = await scenes(page);
    await capture(page, width + "-preview");
    await page.click("#toggle");
    await page.waitForSelector("body[data-sending]");
    assert.equal(await page.textContent("#viewers"), "0");
    assert.equal(await page.getAttribute("#open-screen", "href"), "/?ch=main&video=1");
    await receiver.click("#studio-watch");
    await receiver.waitForSelector("#studio-screen:visible");
    await page.waitForFunction(() => document.querySelector("#viewers").textContent === "1");
    await capture(page, width + "-live");
    await capture(receiver, width + "-receiver");
    // Compare a small colour grid at the receiver with the two real scenes.
    // Animation and JPEG may change the pixels, so choose the nearer scene.
    const read = (tab, id) => tab.evaluate(id => {
      const small = document.createElement("canvas");
      small.width = 16;
      small.height = 9;
      const pen = small.getContext("2d");
      pen.drawImage(document.getElementById(id), 0, 0, small.width, small.height);
      return Array.from(pen.getImageData(0, 0, small.width, small.height).data);
    }, id);
    const distance = (a, b) => a.reduce((total, point, i) => total + Math.abs(point - b[i]), 0);
    const incoming = await read(receiver, "studio-screen");
    await page.click("[data-scene=tide]");
    await page.waitForSelector("#take:visible");
    const rain = await read(page, "output");
    const tide = await read(page, "preview");
    assert(distance(incoming, rain) < distance(incoming, tide));
    const standby = await read(receiver, "studio-screen");
    assert(distance(standby, rain) < distance(standby, tide));
    await capture(page, width + "-cut");
    await page.click("#take");
    await receiver.waitForFunction(([old, next]) => {
      const small = document.createElement("canvas");
      small.width = 16;
      small.height = 9;
      const pen = small.getContext("2d");
      pen.drawImage(document.querySelector("#studio-screen"), 0, 0, small.width, small.height);
      const data = pen.getImageData(0, 0, small.width, small.height).data;
      const difference = pixels => pixels.reduce((n, s, i) => n + Math.abs(s - data[i]), 0);
      return difference(next) < difference(old);
    }, [rain, tide]);
    const onAir = await read(receiver, "studio-screen");
    report.confirmed = Number(await page.textContent("#viewers"));
    report.received = { fromRain: distance(onAir, rain), fromTide: distance(onAir, tide) };
    assert(report.received.fromTide < report.received.fromRain);
    assert.equal(report.confirmed, 1);
    await page.click("[data-scene=vinyl]");
    await capture(page, width + "-vinyl");
    if (width === 1440) {
      await receiver.click("#studio-watch");
      await page.waitForFunction(() => document.querySelector("#viewers").textContent === "0");
      assert(await page.isVisible("body[data-sending]"));
      await receiver.goto(origin + "/?ch=main&video=1", { waitUntil: "domcontentloaded" });
      await receiver.waitForSelector("#studio-screen:visible");
      await page.click("#toggle");
    } else if (width === 390) {
      await page.bringToFront();
      await page.evaluate(() => {
        const preview = document.querySelector("#preview");
        const capture = preview.captureStream.bind(preview);
        preview.captureStream = fps => {
          const stream = capture(fps);
          window.clipTrack = stream.getVideoTracks()[0];
          return stream;
        };
      });
      await page.click("#record");
      assert.equal(await page.evaluate(() => window.clipTrack.readyState), "live");
      await page.selectOption("#channel", "cinema");
      await page.waitForFunction(() => document.querySelector("#channel").value === "cinema"
        && !document.querySelector("#toggle").disabled && !document.body.hasAttribute("data-engaged"));
      assert.equal(await page.evaluate(() => window.clipTrack.readyState), "ended");
      assert.equal(await page.getAttribute("#save", "href"), null);
      assert.equal(await page.isVisible("#save"), false);
    } else {
      await page.close();
    }
    await receiver.waitForSelector("#studio-screen", { state: "hidden" });
    assert.equal(await receiver.getAttribute("#studio-watch", "aria-pressed"), "false");
    const empty = await read(receiver, "studio-screen");
    assert(empty.every(v => v === 0));
    if (width === 1440) {
      await page.bringToFront();
      await page.waitForSelector("#record:enabled");
      report.clip = await clip(page);
    }
    assert.equal(await receiver.evaluate(() => window.deviceRequests), 0);
    if (!page.isClosed()) assert.equal(await page.evaluate(() => window.deviceRequests), 0);
    assert.deepEqual(writes, []);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify(report));
  } catch (error) {
    console.error("Scenario failed", width, errors, writes);
    if (!page.isClosed()) console.error(await page.locator("body").innerText());
    if (screens && !page.isClosed()) await page.screenshot({ path: path.join(screens, "error-" + width + ".png") });
    if (screens) await receiver.screenshot({ path: path.join(screens, "receiver-error-" + width + ".png") });
    throw error;
  } finally {
    await desk.close();
    await audience.close();
  }
}

async function run() {
  const browser = await ({ chromium, firefox, webkit })[engine].launch();
  try {
    if (engine === "chromium") {
      const failures = [];
      for (const [width, height] of [[1440, 960], [390, 844], [320, 568]]) {
        try { await session(browser, width, height); }
        catch (error) { failures.push(error); }
      }
      if (failures.length) throw new AggregateError(failures, "Studio scenarios failed");
    }
    await autoScenes({ browser, origin, capture });
    if (output === "aircheck") await require("./radio_output_browser.cjs")({ browser, origin, capture, screens });
  } finally {
    await browser.close();
  }
}
run().catch(error => { console.error(error); process.exitCode = 1; });
