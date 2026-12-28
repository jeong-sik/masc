// Draw a silent studio feed on the listening page. Nothing in this view
// switches the radio player or starts an audio or microphone track.
(() => {
  "use strict";

  const $ = id => document.getElementById(id);
  const tools = $("studio-tools");
  const screen = $("studio-screen");
  const toggle = $("studio-watch");
  const link = $("studio-link");
  const message = $("studio-message");
  const t = (en, ko) => window.RadioListening?.isKorean ? ko : en;
  const promptTimeout = 8000;
  let first = new URLSearchParams(location.search).get("video") === "1";
  let channel = null;
  let socket = null;
  let deadline = null;
  let received = false;

  function label() {
    link.textContent = t("Station studio ↗", "방송국 콘솔 ↗");
    toggle.textContent = !socket ? t("Watch video", "영상 보기")
      : received ? t("Audio only", "소리만 듣기") : t("Cancel", "연결 취소");
    toggle.setAttribute("aria-pressed", String(!!socket));
  }

  function tell(text) {
    message.hidden = !text;
    message.textContent = text;
  }

  function disconnect(text = "") {
    const previous = socket;
    socket = null;
    clearTimeout(deadline);
    previous?.close();
    received = false;
    screen.hidden = true;
    screen.getContext("2d").clearRect(0, 0, screen.width, screen.height);
    tell(text);
    label();
  }

  function trouble() {
    disconnect(t("Video lost. Try watching again.", "영상이 끊겼어요. 영상 보기를 다시 눌러 주세요."));
  }

  function arm() {
    clearTimeout(deadline);
    deadline = setTimeout(trouble, promptTimeout);
  }

  function connect() {
    if (socket || !channel) return;
    const url = new URL("/studio/watch", location.origin);
    url.protocol = location.protocol === "https:" ? "wss:" : "ws:";
    url.searchParams.set("ch", channel);
    try {
      socket = new WebSocket(url);
    } catch {
      trouble();
      return;
    }
    const stream = socket;
    tell(t("Waiting for a picture…", "첫 화면을 기다리고 있어요."));
    label();
    arm();
    stream.onmessage = async event => {
      if (socket !== stream) return;
      try {
        const picture = await createImageBitmap(event.data);
        try {
          if (socket !== stream || stream.readyState !== WebSocket.OPEN) return;
          screen.getContext("2d").drawImage(picture, 0, 0, screen.width, screen.height);
          if (!received) {
            screen.hidden = false;
            received = true;
            tell("");
            label();
          }
          arm();
          stream.send("shown");
        } finally {
          picture.close();
        }
      } catch {
        if (socket === stream) trouble();
      }
    };
    stream.onclose = event => {
      if (socket !== stream) return;
      if (event.code === 4102) disconnect(t("No video on this channel.", "이 채널에서 송출 중인 영상이 없어요."));
      else if (event.code === 1000) disconnect(t("Video ended.", "영상 송출이 끝났어요."));
      else trouble();
    };
  }

  toggle.onclick = () => socket ? disconnect() : connect();
  window.addEventListener("pagehide", () => disconnect());
  window.RadioStudioWatch = {
    configure(id) {
      if (id !== channel) {
        disconnect();
        channel = id;
      }
      tools.hidden = !channel;
      if (!channel) return;
      link.href = "/studio?ch=" + encodeURIComponent(channel);
      toggle.hidden = !window.WebSocket || !window.createImageBitmap;
      label();
      if (first) {
        first = false;
        if (!toggle.hidden) connect();
        else tell(t("This browser cannot view video.", "이 브라우저에서 영상 보기를 지원하지 않아요."));
      }
    },
  };
})();
