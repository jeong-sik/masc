"""Opt-in local browser checks. Supply Playwright, a Chrome for Testing executable and the
masc-addon-worker the checked build installed."""

import argparse
import json
from pathlib import Path
import subprocess

from playwright.sync_api import sync_playwright, expect


class Camera:
    def __init__(self, worker):
        self.process = subprocess.Popen(
            [worker, "camera", "--port", "0"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.index = 0

    def call(self, op=None):
        self.index += 1
        args = {"context": {"instance_id": "fake", "incarnation": "fake"}}
        if op:
            args.update(request_id="request-" + str(self.index), action={
                "action_id": op, "refs": [{"kind": "addon_output", "id": "sample", "revision_digest": "test"}],
                "subject_key": "demo", "source_event_id": "test", "patch_id": "patch", "cable_id": "role"})
        else:
            args.update(binding={"sources": []}, sources=[])
        request = {"jsonrpc": "2.0", "id": self.index, "method": "tools/call",
                   "params": {"name": "request_preview" if op else "lane_observe", "arguments": args}}
        self.process.stdin.write(json.dumps(request) + "\n")
        self.process.stdin.flush()
        body = json.loads(self.process.stdout.readline())["result"]["structuredContent"]
        if op:
            assert body["status"] == "confirmed"
            body = body["output"]
        fields = body["rows"][0]["fields"]
        assert set(fields) == {"state", "preview_url", "revision"}
        return fields

    def close(self):
        self.process.stdin.close()
        assert self.process.wait(timeout=10) == 0


def verify(camera, browser, output):
    initial = camera.call()
    url = initial["preview_url"]
    assert initial["state"] == "idle" and url.startswith("http://127.0.0.1:")
    assert camera.call("request_preview")["state"] == "requested"
    context = browser.new_context(permissions=["camera"], viewport={"width": 990, "height": 900})
    requests = []
    errors = []
    context.on("request", lambda r: requests.append((r.url, r.post_data)))
    context.on("weberror", lambda e: errors.append(str(e.error)))
    context.add_init_script("""
      const media = navigator.mediaDevices;
      if (media) {
        const original = media.getUserMedia.bind(media);
        window.calls = [];
        window.tracks = [];
        media.getUserMedia = async constraints => {
          if (constraints.audio !== false) throw Error('audio requested');
          calls.push(constraints);
          if (window.rejectNext) { window.rejectNext = false; throw new DOMException('deny','NotAllowedError'); }
          const stream = await original(constraints);
          tracks.push(...stream.getTracks());
          if (window.delay) await new Promise(resolve => {window.continueCapture = resolve});
          return stream;
        };
      }
    """)
    page = context.new_page()
    page.goto(url)
    status = page.locator("#status")
    def shows(name):
        expect(status).to_have_attribute("data-state", name, timeout=12000)
        assert camera.call()["state"] == name
    def snap(name):
        if output:
            page.screenshot(path=output + "-" + name + ".png", full_page=True)
    shows("requested")
    assert page.evaluate("calls.length") == 0
    snap("request")
    page.click("#decline")
    shows("declined")
    assert page.evaluate("calls.length") == 0
    page.click("#start")
    shows("live")
    assert page.evaluate("view.videoWidth > 0 && !view.paused && view.srcObject.getAudioTracks().length === 0")
    expect(page.locator("select option")).to_have_count(2)
    original = page.locator("#devices").input_value()
    assert original
    print("PASS consent and video frames from two virtual cameras without audio", flush=True)
    snap("live")
    other = context.new_page()
    other.goto(url)
    expect(other.locator("#status")).to_have_attribute("data-state", "live")
    expect(other.locator("#start")).to_be_disabled()
    assert other.evaluate("calls.length") == 0
    other.close()
    # Lose the replacement before its play() promise resolves. The original
    # camera must keep playing, even when the late promise eventually settles.
    page.evaluate("""() => {
        const play = view.play.bind(view);
        view.play = () => {
          view.play = play;
          const track = view.srcObject.getVideoTracks()[0];
          return new Promise(resolve => {
            window.finishFailedSwitch = resolve;
            track.stop();
            track.dispatchEvent(new Event('ended'));
          });
        };
    }""")
    page.select_option("#devices", index=1)
    expect(page.locator("#hint")).to_contain_text("계속 사용", timeout=7000)
    page.evaluate("window.finishFailedSwitch()")
    shows("live")
    assert page.evaluate("tracks.map(t=>t.readyState)") == ["live", "ended"]
    assert page.evaluate("view.srcObject.getVideoTracks()[0] === tracks[0] && !view.paused")
    assert page.locator("#devices").input_value() == original
    print("PASS removed candidate leaves current camera playing after its delayed play settles", flush=True)
    # A new track can be live before it has supplied its first frame.
    page.evaluate("""() => {
        delete view.play;
        const play = HTMLVideoElement.prototype.play;
        HTMLVideoElement.prototype.play = function () {
          HTMLVideoElement.prototype.play = play;
          return new Promise(resolve => {
            window.resumePlay = () => resolve(play.call(this));
            view.dataset.pending = 'play';
          });
        };
    }""")
    page.select_option("#devices", index=1)
    expect(page.locator("#view")).to_have_attribute("data-pending", "play")
    assert page.evaluate("view.srcObject.getVideoTracks()[0] === tracks[0] && !view.paused")
    page.evaluate("window.resumePlay()")
    expect(page.locator("#devices")).to_be_enabled()
    assert page.evaluate("tracks.map(t=>t.readyState)") == ["ended", "ended", "live"]
    current = page.locator("#devices").input_value()
    assert original != current and page.evaluate("tracks.at(-1).getSettings().deviceId") == current
    page.evaluate("window.rejectNext = true")
    page.select_option("#devices", index=0)
    expect(page.locator("#hint")).to_contain_text("계속 사용")
    assert page.locator("#devices").input_value() == current
    assert page.evaluate("tracks.map(t=>t.readyState)") == ["ended", "ended", "live"]
    print("PASS competing tab, switch and failed switch", flush=True)
    assert camera.call("disconnect")["state"] == "stopping"
    shows("stopped")
    assert page.evaluate("tracks.every(t=>t.readyState==='ended')")
    page.evaluate("window.rejectNext = true")
    page.click("#start")
    shows("denied")
    page.evaluate("window.delay = true")
    page.click("#start")
    shows("opening")
    expect(page.locator("#stop")).to_be_visible()
    for _ in range(100):
        if page.evaluate("!!window.continueCapture"):
            break
        page.wait_for_timeout(50)
    page.click("#stop")
    shows("stopped")
    page.evaluate("window.continueCapture()")
    assert page.evaluate("tracks.every(t=>t.readyState==='ended')")
    page.evaluate("window.delay = false")
    page.click("#start")
    shows("live")
    # Hold the local reply after the worker has recorded the track loss.
    page.evaluate("""() => {
        const fetch = window.fetch;
        window.fetch = async (url, options) => {
          const reply = await fetch(url, options);
          if (options.body && JSON.parse(options.body).event === 'lost') {
            window.fetch = fetch;
            const value = await reply.json();
            await new Promise(resolve => {
              window.resumeLost = resolve;
              view.dataset.pending = 'lost';
            });
            return {ok: true, json: async () => value};
          }
          return reply;
        };
        tracks.at(-1).stop();
        tracks.at(-1).dispatchEvent(new Event('ended'));
    }""")
    expect(page.locator("#view")).to_have_attribute("data-pending", "lost")
    shows("lost")
    assert camera.call("request_preview")["state"] == "requested"
    shows("requested")
    page.evaluate("window.resumeLost()")
    assert status.get_attribute("data-state") == "requested"
    page.click("#decline")
    shows("declined")
    print("PASS disconnection, refusal, cancelled grant and simulated removal", flush=True)
    page.set_viewport_size({"width": 360, "height": 780})
    page.click("#start")
    shows("live")
    assert page.evaluate("document.documentElement.scrollWidth<=innerWidth")
    snap("phone")
    page.goto("about:blank")
    for _ in range(50):
        if camera.call()["state"] == "stopped":
            break
        page.wait_for_timeout(100)
    assert camera.call()["state"] == "stopped"
    for target, data in requests:
        assert target in {url + end for end in ("", "state", "event", "camera.css", "camera.js")}, target
        if data:
            assert set(json.loads(data)) in ({"event", "lease"}, {"event", "epoch", "revision"})
            assert current not in data and original not in data
    assert not errors, errors
    context.close()
    print("PASS mobile fit, page exit, local request allowlist and status-only MCP", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chrome")
    parser.add_argument("--worker", type=Path, required=True)
    parser.add_argument("--screens")
    args = parser.parse_args()
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.chrome, headless=True,
            args=["--use-fake-device-for-media-stream=device-count=2", "--mute-audio"])
        camera = Camera(str(args.worker.resolve(strict=True)))
        try:
            print("Isolated Chromium", browser.version, flush=True)
            verify(camera, browser, args.screens)
        finally:
            camera.close()
            browser.close()


if __name__ == "__main__":
    main()
