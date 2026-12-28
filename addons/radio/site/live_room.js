/* UI for a private conversation or a two-voice sound check. */
(function () {
  "use strict";
  const part = name => document.getElementById("live-" + name);
  const put = (name, text) => { part(name).textContent = text; };

  function bind({ language: t, channel, interrupt, useDraft }) {
    const dialog = part("room");
    const button = part("open");
    if (!dialog || !button || !dialog.showModal) return null;
    let availability, target, call, draft;
    let studio = false;
    let muted = false;
    let reading = false;
    let leavingCall = false;
    const preview = window.RadioLivePreview?.bind({
      language: t, channel, interrupt, useDraft, inCall: () => Boolean(call) || dialog.open,
    });
    const openingLine = () => part("opening").value.trim();

    function status(code, message) {
      dialog.dataset.call = code;
      part("opening").setAttribute("aria-invalid", String(code === "missing-opening"));
      put("call-state", message);
    }

    function idle() {
      status("idle", studio ? t("Off air", "방송에 나가지 않음") : t("Microphone off", "마이크 꺼짐"));
    }

    function review() {
      part("draft").hidden = !draft;
      part("apply").disabled = reading;
      put("review", reading
        ? t("Requests are closed during readings.", "낭독 중에는 신청할 수 없어요.")
        : t("Review your draft on the request form before sending.", "신청 화면에서 수정한 뒤 직접 보내세요."));
    }

    function clear() {
      draft = null;
      review();
      for (const name of ["left", "right", "song", "message", "usage", "programme", "current", "previous"]) {
        put(name, "");
      }
      part("facts").hidden = true;
      part("lines").hidden = true;
    }

    function controls(busy) {
      const focused = document.activeElement;
      part("listener").disabled = busy;
      part("studio").disabled = busy;
      part("start").hidden = busy;
      part("opening").disabled = busy;
      part("stop").hidden = !busy;
      part("stop").disabled = false;
      part("mute").hidden = true;
      // Hiding the tab ends a call, too. Retain the focus in the open
      // dialog without activating the window or resuming playback.
      if (!dialog.open) return;
      if (busy && focused === part("start")) part("stop").focus();
      if (!busy && [part("stop"), part("mute"), part("call-state")].includes(focused)) part("start").focus();
    }

    function select(duet) {
      studio = duet;
      clear();
      part("listener").setAttribute("aria-pressed", String(!studio));
      part("studio").setAttribute("aria-pressed", String(studio));
      part("topic").hidden = !studio;
      put("left-name", studio ? t("AI host", "AI 진행자") : t("You", "나"));
      put("right-name", studio ? t("AI guest", "AI 패널") : t("AI guide", "AI 안내자"));
      put("about", studio
        ? t("The AI host and guest hear each other. Only you hear the rehearsal. No microphone or broadcast.",
            "두 AI가 서로의 목소리를 듣고 대화합니다. 이 탭에서만 들리고 마이크와 송출은 꺼져 있어요.")
        : t("Ask what just played, or dictate a song request and a message. Only you hear the answer.",
            "“방금 나온 곡이 뭐야?”라고 묻거나 신청곡과 사연을 말해 보세요. 답변은 나만 들어요."));
      put("fee", studio
        ? t("Starting sends your opening line to OpenAI. The station’s API account pays for both AI connections by duration and model usage. End the rehearsal to disconnect both.",
            "시작하면 첫 멘트를 OpenAI로 보냅니다. 두 AI의 연결 시간과 모델 사용량이 각각 방송국의 API 계정에 청구됩니다. 종료를 누르면 둘 다 끊깁니다.")
        : t("Starting pauses this tab’s radio and sends mic audio and requested programme details to OpenAI. The station’s API account pays for connection time and model usage. Muting keeps the call running. Choose End to disconnect.",
            "시작하면 이 탭의 방송을 멈추고 마이크 음성과 요청한 방송 정보를 OpenAI로 보냅니다. 연결 시간과 모델 사용량은 방송국의 API 계정에 청구됩니다. 음소거 중에도 요금이 발생하니 대화를 마치면 종료를 눌러 주세요."));
      put("start", studio ? t("Start AI rehearsal", "AI 리허설 시작") : t("Start with microphone", "마이크로 대화 시작"));
      const supported = window.isSecureContext && window.RTCPeerConnection && window.AudioContext &&
        window.RadioLivePeer && window.RadioLiveAudio && window.RadioLiveTools &&
        (studio || navigator.mediaDevices?.getUserMedia);
      part("start").disabled = !supported || availability !== "ready";
      if (!supported) {
        status("problem", t("Open this page in a browser with WebRTC on localhost.", "WebRTC를 지원하는 로컬 브라우저에서 열어 주세요."));
      } else {
        idle();
      }
    }

    function progress(state) {
      const label = {
        starting: t("Opening audio…", "오디오 준비 중"),
        permission: t("Allow the microphone in this tab.", "이 탭에서 마이크 사용을 허용해 주세요."),
        connecting: t("Connecting…", "연결 중"),
        connected: studio ? t("Rehearsal in progress", "리허설 중") : t("Microphone on", "마이크 켜짐"),
        closing: t("Checking final usage…", "마지막 사용량 확인 중"),
      };
      status(state, label[state]);
      if (state === "closing" && dialog.open &&
          [part("stop"), part("mute")].includes(document.activeElement)) {
        part("call-state").focus();
      }
      part("stop").disabled = state === "closing";
      part("mute").hidden = studio || state !== "connected";
      if (state === "connected") {
        part("lines").hidden = false;
        // Opening the transcript can move the focused control below the dialog.
        if (document.activeElement === part("stop")) part("stop").scrollIntoView({ block: "nearest" });
      }
    }

    function renderFacts(data) {
      const song = entry => [entry?.artist, entry?.title].filter(Boolean).join(" · ");
      put("programme", data.programme || target.name);
      put("current", song(data.song) || data.playing || t("Nothing on air", "현재 방송 없음"));
      put("previous", song(data.previous_song) || t("No earlier song", "이전 곡 없음"));
      part("facts").hidden = false;
    }

    function problemText(code) {
      return ({
        microphone: t("Check microphone permission and input device.", "마이크와 사용 권한을 확인하세요."),
        configuration: t("Check the Live settings.", "Live 설정을 확인하세요."),
        offer: t("Could not open Live. Check the models and access.", "Live를 연결하지 못했습니다. 모델과 권한을 확인하세요."),
        timeout: t("Connection timed out.", "연결 시간이 초과됐습니다."),
        remote: t("The other end closed the session.", "상대가 통화를 종료했습니다."),
        tool: t("The assistant could not finish its lookup.", "안내자가 조회를 마치지 못했습니다."),
      })[code] || t("Voice interrupted. No automatic retry.", "대화가 끊겼습니다. 자동으로 재연결하지 않습니다.");
    }

    function start() {
      if (availability !== "ready" || preview?.active() || call || part("start").disabled
          || channel() !== target?.id || !dialog.open) return;
      const opening = openingLine();
      if (studio && !opening) {
        status("missing-opening", t("Write an opening line first.", "진행자의 첫 멘트를 입력해 주세요."));
        part("opening").focus();
        return;
      }
      clear();
      controls(true);
      muted = false;
      leavingCall = false;
      part("mute").setAttribute("aria-pressed", "false");
      put("mute", t("Mute mic", "마이크 끄기"));
      const resume = interrupt();
      const id = target.id;
      call = window.RadioLiveAudio.open({
        mode: studio ? "studio" : "listener", opening, channel: id,
        onStatus: progress,
        onContext: renderFacts,
        onLine(who, delta) {
          if (typeof delta !== "string") return;
          const line = part(who === "host" || who === "you" ? "left" : "right");
          line.textContent += delta;
          line.scrollTop = line.scrollHeight;
        },
        onDraft(next) {
          if (studio || next.channel !== channel()) return;
          draft = next;
          put("song", next.query || t("Choose a song in the form.", "신청 화면에서 곡을 골라 주세요."));
          put("message", next.note);
          review();
        },
        onUsage({ seconds, tokens }) {
          put("usage", t("Voice " + seconds + "s · " + tokens + " tokens", "음성 " + seconds + "초 · " + tokens + "토큰"));
        },
        onEnd({ problem, incomplete }) {
          call = null;
          const result = problem ? problemText(problem) : t("Ended", "종료됨");
          status(problem || incomplete ? "problem" : "idle",
            result + (incomplete ? t(" · Final usage unknown", " · 최종 사용량 미확인") : ""));
          controls(false);
          if (!leavingCall && !document.hidden && channel() === id) resume();
        },
      });
    }

    function dismiss({ leaving = false } = {}) {
      leavingCall ||= leaving;
      call?.stop(null, leaving);
      if (dialog.open) dialog.close();
      part("opening").value = "";
      clear();
    }
    button.addEventListener("click", () => {
      if (availability !== "ready" || preview?.active() || !target || call || dialog.open) return;
      window.RadioListening?.closePanel();
      put("channel", target.name);
      put("title", button.textContent);
      put("dismiss", t("Close", "닫기"));
      put("listener", t("Talk to AI", "AI와 대화"));
      put("studio", t("AI rehearsal", "AI 리허설"));
      put("topic-label", t("Host’s opening line", "진행자의 첫 멘트"));
      part("opening").placeholder = t("What do you put on when you cook?", "집에서 요리할 때 어떤 음악을 틀어요?");
      put("stop", t("End", "종료"));
      put("current-label", t("On air", "지금"));
      put("previous-label", t("Previous song", "이전 곡"));
      put("draft-title", t("Draft · not sent", "신청 초안 · 전송 전"));
      put("apply", t("Review in request form", "신청 화면으로 옮기기"));
      controls(false);
      select(false);
      dialog.showModal();
    });
    part("listener").addEventListener("click", () => select(false));
    part("studio").addEventListener("click", () => select(true));
    part("opening").addEventListener("input", () => {
      if (dialog.dataset.call === "missing-opening" && openingLine()) idle();
    });
    // Start and End exchange focus. A held Enter belongs to the first
    // button only, including when the other side ends a paid session.
    dialog.addEventListener("keydown", event => {
      if (event.key === "Enter" && event.repeat &&
          [part("start"), part("stop"), part("mute")].includes(event.target)) {
        event.preventDefault();
      }
    });
    part("start").addEventListener("click", start);
    part("stop").addEventListener("click", () => call?.stop());
    part("mute").addEventListener("click", () => {
      if (!call || studio) return;
      muted = !muted;
      call.mute(muted);
      part("mute").setAttribute("aria-pressed", String(muted));
      put("mute", muted ? t("Unmute mic", "마이크 켜기") : t("Mute mic", "마이크 끄기"));
      status("connected", muted ? t("Muted · still connected", "음소거 · 연결 유지 중") : t("Microphone on", "마이크 켜짐"));
    });
    part("apply").addEventListener("click", () => {
      if (!draft || reading || draft.channel !== channel()) return;
      const focus = useDraft(draft);
      if (focus) {
        dismiss();
        focus();
      }
    });
    part("dismiss").addEventListener("click", () => dismiss());
    dialog.addEventListener("cancel", event => { event.preventDefault(); dismiss(); });
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) call?.stop();
    });
    window.addEventListener("pagehide", () => dismiss({ leaving: true }));

    return {
      configure(state, next) {
        if (!next || target?.id !== next.id || availability !== state) dismiss({ leaving: true });
        availability = state;
        target = next;
        button.hidden = !next || state !== "ready";
        button.textContent = t("AI voice", "AI 음성 대화");
        preview?.configure(state, next);
      },
      busy: () => Boolean(call || preview?.busy()),
      reading(value) { reading = value; review(); preview?.reading(value); },
    };
  }

  window.RadioLiveRoom = { bind };
})();
