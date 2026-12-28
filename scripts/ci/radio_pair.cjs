// Manual integration probe. Both feature heads are checked out separately in the workflow.
const assert = require("node:assert/strict");
const path = require("node:path");
const requireDashboard = require("node:module").createRequire(path.resolve("dashboard/package.json"));
const { chromium, firefox, webkit } = requireDashboard("playwright");
const [origin, out] = process.argv.slice(2);

async function exercise(engine, name, index) {
  const browser = await engine.launch();
  const errors = [];
  const writes = [];
  const violations = [];
  const channel = "main";
  const url = origin + "/?ch=" + channel;
  const scene = "#studio-screen";
  async function open() {
    const context = await browser.newContext({
      viewport: { width: 390, height: 844 }, locale: "ko-KR", serviceWorkers: "block",
    });
    context.setDefaultTimeout(15000);
    await context.route("**/*", route => {
      const request = route.request();
      const target = new URL(request.url());
      if (target.origin !== origin) return route.abort();
      if (request.method() === "POST") {
        writes.push(target.pathname);
        if (!["/request", "/request/status"].includes(target.pathname)) return route.abort();
      }
      if (target.pathname === "/discover") return route.fulfill({ json: { items: [] } });
      return route.continue();
    });
    const tab = await context.newPage();
    tab.on("pageerror", error => errors.push(String(error)));
    tab.on("console", msg => {
      if (msg.text().includes("Refused to connect") || msg.text().includes("Content-Security-Policy")) {
        violations.push(msg.text().slice(0, 140));
      }
    });
    await tab.addInitScript(() => {
      window.deviceAttempts = 0;
      if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices, "getUserMedia", {
        value: () => { ++window.deviceAttempts; throw new Error("No real input"); },
      });
    });
    return tab;
  }
  let sender, receiver;
  try {
    sender = await open();
    receiver = await open();
    await receiver.goto(url, { waitUntil: "domcontentloaded" });
    await receiver.waitForSelector("#studio-link");
    assert.equal(await receiver.locator("#studio-link").getAttribute("href"), "/studio?ch=main");
    await sender.goto(new URL(await receiver.locator("#studio-link").getAttribute("href"), origin).href,
      {waitUntil: "domcontentloaded"});
    await sender.click("#toggle:enabled");
    await sender.waitForSelector("body[data-sending]");
    await receiver.bringToFront();
    await receiver.click("#studio-watch");
    await receiver.waitForSelector(scene + ":visible");
    await sender.waitForFunction(() => document.querySelector("#viewers").textContent === "1");
    const sample = () => receiver.evaluate(() => {
      const source = document.getElementById("studio-screen");
      const copy = document.createElement("canvas");
      copy.width = 64;
      copy.height = 36;
      copy.getContext("2d").drawImage(source, 0, 0, 64, 36);
      return copy.toDataURL();
    });
    const firstFrame = await sample();
    const song = "아침 산책 " + index;
    await receiver.fill("#req-listener", "손님 " + index);
    await receiver.fill("#req-query", song);
    const sent = receiver.waitForResponse(origin + "/request");
    await receiver.click("#request-submit");
    assert.equal((await sent).status(), 201);
    await receiver.waitForFunction(() => !document.querySelector("#req-query").value);
    await receiver.click("#my-requests");
    const received = "#inbox-items[aria-busy=false] > li[data-state=received]";
    await receiver.waitForSelector(received);
    assert.equal(await receiver.locator(received + " h4").textContent(), song);
    assert(await receiver.isVisible(scene));
    assert.notEqual(await sample(), firstFrame);
    await receiver.locator(received).evaluate(el => el.scrollIntoView({ block: "center" }));
    await receiver.screenshot({ path: path.join(out, name + "-receipt.png") });
    await receiver.locator("#channels button[aria-pressed=false]").filter({hasText:"Cinema Wave"}).click();
    await receiver.waitForURL(origin + "/?ch=cinema", {waitUntil:"commit"});
    await receiver.waitForSelector(scene, { state: "hidden" });
    await sender.waitForFunction(() => document.querySelector("#viewers").textContent === "0");
    assert(await sender.isVisible("body[data-sending]"));
    await receiver.waitForFunction(() => document.querySelector("#inbox-footer").hidden &&
      !document.querySelector("#inbox-items").childElementCount &&
      document.querySelector("#inbox-items").getAttribute("aria-busy") === "false");
    await receiver.locator("#channels button[aria-pressed=false]").filter({hasText:"Main Stream"}).click();
    await receiver.waitForURL(url, { waitUntil: "commit" });
    await receiver.waitForSelector(received);
    assert.equal(await receiver.locator(received + " h4").textContent(), song);
    assert(await receiver.isHidden(scene));
    await receiver.click("#studio-watch");
    await receiver.waitForSelector(scene + ":visible");
    await receiver.locator(scene).evaluate(el => el.scrollIntoView({ block: "center" }));
    await receiver.screenshot({ path: path.join(out, name + "-resumed.png") });
    await sender.click("#toggle");
    await receiver.waitForSelector(scene, { state: "hidden" });
    assert.equal(await receiver.evaluate(() => window.deviceAttempts), 0);
    assert.equal(await sender.evaluate(() => window.deviceAttempts), 0);
    assert.equal(writes.filter(p => p === "/request").length, 1);
    assert(writes.filter(p => p === "/request/status").length >= 2);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({engine:name,version:browser.version(),requestCount:1,
      statusReads:writes.filter(p => p === "/request/status").length,
      framesChanged:true,otherChannelEmpty:true,disconnected:true,resumed:true,closed:true,errors}));
  } catch (error) {
    console.error(name, errors, writes, violations);
    for (const [tab,role] of [[sender,"desk"],[receiver,"screen"]]) {
      if (tab && !tab.isClosed()) {
        console.error(role, await tab.evaluate(() => ["problem","state","studio-message","req-feedback","inbox-status"]
          .map(id => document.getElementById(id)?.textContent).filter(Boolean)));
        await tab.screenshot({path:path.join(out,name+"-"+role+"-failure.png")});
      }
    }
    throw error;
  } finally {
    await browser.close();
  }
}

(async () => {
  const failures = [];
  for (const [index, [key, engine]] of Object.entries({chromium,firefox,webkit}).entries()) {
    try { await exercise(engine, key, index); }
    catch (error) { failures.push(error); }
  }
  if (failures.length) throw new AggregateError(failures, "Pair scenarios failed");
})().catch(error => {console.error(error);process.exitCode = 1;});
