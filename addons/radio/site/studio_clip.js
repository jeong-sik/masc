// A ten-second export of the preview canvas only. No microphone, system
// audio, player elements or images from another origin enter this stream.
(() => {
  "use strict";

  const SECONDS = 10;
  const FPS = 24;
  const FORMATS = ["video/webm;codecs=vp8", "video/webm", "video/mp4"];

  window.RadioStudioClip = (canvas, t) => {
    const action = document.getElementById("record");
    const status = document.getElementById("record-state");
    const save = document.getElementById("save");
    const format = window.MediaRecorder?.isTypeSupported && canvas.captureStream
      && FORMATS.find(type => MediaRecorder.isTypeSupported(type));
    let supported = false;
    let current = null;
    let url = null;
    const unavailable = t("Video export isn't supported in this browser.", "이 브라우저에서는 영상을 저장할 수 없어요.");
    const failure = t("Could not finish the clip. Try again.", "영상을 저장하지 못했어요. 다시 시도하세요.");

    function update() {
      action.textContent = current ? t("Cancel clip", "만들기 취소") : t("Make a 10s clip", "10초 영상 만들기");
      action.disabled = !current && (!supported || !format);
    }
    function clear() {
      if (url) URL.revokeObjectURL(url);
      url = null;
      save.hidden = true;
      save.removeAttribute("href");
    }
    function finish(session, message) {
      if (current !== session) return;
      current = null;
      clearInterval(session.ticker);
      for (const track of session.stream.getTracks()) track.stop();
      if (session.recorder?.state === "recording") session.recorder.stop();
      status.textContent = message;
      update();
    }
    function cancel() {
      if (current) finish(current, t("Clip cancelled.", "영상 만들기를 취소했어요."));
    }

    function start() {
      if (current) return cancel();
      if (!supported || !format || document.hidden) return;
      clear();
      try {
        current = { stream: canvas.captureStream(FPS) };
        const session = current;
        const recorder = new MediaRecorder(session.stream, { mimeType: format });
        session.recorder = recorder;
        const chunks = [];
        recorder.ondataavailable = event => {
          if (current === session && event.data.size > 0) chunks.push(event.data);
        };
        recorder.onerror = () => finish(session, failure);
        recorder.onstop = () => {
          if (current !== session) return;
          if (!session.complete || !chunks.length) return finish(session, failure);
          const ext = format === "video/mp4" ? "mp4" : "webm";
          url = URL.createObjectURL(new Blob(chunks, { type: recorder.mimeType || format }));
          save.download = "radio-preview." + ext;
          save.href = url;
          save.hidden = false;
          finish(session, t("Clip ready", "영상이 준비됐어요."));
        };
        recorder.start();
        update();
        const end = performance.now() + SECONDS * 1000;
        function tick() {
          if (current !== session) return;
          const remaining = Math.ceil((end - performance.now()) / 1000);
          if (remaining > 0) {
            status.textContent = t("Recording · " + remaining + "s left", "녹화 중 · " + remaining + "초 남음");
          } else {
            clearInterval(session.ticker);
            session.complete = true;
            if (recorder.state === "recording") recorder.stop();
          }
        }
        session.ticker = setInterval(tick, 100);
        tick();
      } catch {
        if (current) finish(current, failure);
        else status.textContent = failure;
      }
    }

    action.addEventListener("click", start);
    document.addEventListener("visibilitychange", () => { if (document.hidden) cancel(); });
    if (!format) status.textContent = unavailable;
    return {
      get recording() { return !!current; },
      ready(value) {
        supported = value;
        if (!value) cancel();
        update();
      },
      reset() {
        cancel();
        clear();
        status.textContent = format
          ? t("Save a silent video of the preview.", "미리보기를 무음 영상으로 저장합니다.") : unavailable;
      },
    };
  };
})();
