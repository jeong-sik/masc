/* The local preview reads one channel. It cannot start a paid voice session. */
(function () {
  "use strict";
  const el = name => document.getElementById("preview-" + name);
  const put = (name, value) => { el(name).textContent = value; };
  const modes = { listener: "songs", studio: "script", device: "check" };

  function bind({ language: t, channel, interrupt, useDraft, inCall }) {
    const dialog = el("room");
    const entries = { listener: el("open"), studio: el("open-script"), device: el("open-check") };
    if (!dialog?.showModal || Object.values(entries).some(button => !button)) return null;

    let target, mode, reading = false;
    let read, facts, checking, narration;
    let nextLine = 0;
    const current = () => dialog.open && target && target.id === channel();
    const voices = () => window.RadioListening?.localVoices() ?? [];
    const level = () => window.RadioPlayer?.outputLevel() ?? 0;
    const supported = id => window.AudioContext && window.RadioLivePeer &&
      (id === "audio" || (window.isSecureContext && window.RTCPeerConnection));

    function handoff() {
      const waiting = Boolean(read);
      const closed = reading || facts?.requests_open === false;
      const canMove = !waiting && !closed && facts?.requests_open === true;
      el("apply").disabled = !canMove || !(el("query").value.trim() || el("note").value.trim());
      put("handoff", waiting ? t("Reading this channel…", "선곡을 확인하고 있어요.")
        : closed ? t("Requests are closed during readings.", "낭독 중에는 신청할 수 없어요.")
        : !canMove ? t("Could not read the channel. Refresh to retry.", "채널을 읽지 못했어요. 새로고침으로 다시 확인하세요.")
        : t("Review the draft in the form before sending.", "옮긴 뒤 신청 화면에서 직접 보내세요."));
    }

    function song(track) {
      return track?.title ? [track.artist, track.title].filter(Boolean).join(" · ") : "";
    }

    function showSongs() {
      put("programme", facts?.programme || target.name);
      const unknown = read ? t("Loading…", "조회 중…") : t("Unavailable", "조회 실패");
      put("current", !facts ? unknown : song(facts.song) || facts.playing || t("No song on air", "방송 중인 곡 없음"));
      put("previous", !facts ? unknown : song(facts.previous_song) || t("No earlier song", "이전 곡 없음"));
      el("now").disabled = !song(facts?.song);
      el("last").disabled = !song(facts?.previous_song);
      handoff();
    }

    async function refresh() {
      read?.abort();
      const query = read = new AbortController();
      facts = null;
      showSongs();
      const response = await window.RadioLiveTools?.context?.(target.id, query.signal);
      if (read !== query || !current()) return;
      read = null;
      facts = response?.facts;
      showSongs();
    }

    function choose(track) {
      const title = song(track);
      if (!title) return;
      el("query").value = title;
      handoff();
      el("query").focus();
    }
    el("now").onclick = () => choose(facts?.song);
    el("last").onclick = () => choose(facts?.previous_song);
    el("refresh").onclick = refresh;
    for (const id of ["query", "note"]) el(id).oninput = handoff;
    el("apply").onclick = () => {
      if (!current() || mode !== "listener" || reading || facts?.requests_open !== true || el("apply").disabled) return;
      const query = el("query").value.trim(), note = el("note").value.trim();
      if (!query && !note) return;
      const focus = useDraft({ channel: target.id, query, note });
      if (!focus) return put("handoff", t("The request form is unchanged.", "기존 신청 화면은 그대로예요."));
      dismiss();
      focus();
    };

    function showLine(index) {
      const role = index ? "panel" : "host";
      el("line").hidden = false;
      put("line", el(role + "-label").textContent + "　" + el(role).value.trim());
      nextLine = 1 - index;
    }
    function script(message) {
      const busy = Boolean(narration);
      const missing = !el("host").value.trim() || !el("panel").value.trim();
      const local = voices();
      el("host").readOnly = el("panel").readOnly = busy;
      el("next").disabled = busy || missing;
      el("read").disabled = !busy && (missing || !local.length || !level());
      put("read", busy ? t("Stop", "읽기 중지") : t("Listen on device", "기기로 듣기"));
      put("voice", message || (busy ? t("Reading on device…", "기기 내장 음성으로 읽고 있어요.")
        : missing ? t("Write both lines to rehearse.", "두 사람의 대사를 적어 주세요.")
        : !local.length ? t("No local voice for this language. Step through the script instead.",
          "이 언어의 내장 음성이 없어요. 한 줄씩 넘기며 연습할 수 있어요.")
        : !level() ? t("Unmute the player to listen.", "음소거를 풀고 볼륨을 올리면 들을 수 있어요.")
        : local.length === 1 ? t("Both lines use the same local voice.", "내장 음성 하나로 두 대사를 읽어요.")
        : t("The two parts use different local voices.", "기기 내장 음성 두 개로 읽어요.")));
    }
    function finishReading(resume, message) {
      if (!narration) return;
      const active = narration;
      narration = null;
      if (active.line) {
        try { window.speechSynthesis.cancel(); }
        catch { message = t("Could not stop the device voice.", "기기 음성을 멈추지 못했어요."); }
      }
      script(message);
      if (resume && !document.hidden && current()) active.resume();
    }
    function speak(index) {
      const local = voices();
      const voice = local[index] || local[0];
      const volume = level();
      if (!voice || !volume) return finishReading(true);
      const failure = () => finishReading(true, t("Playback failed. Try stepping through the script.",
        "내장 음성을 재생하지 못했어요. 한 줄씩 넘겨 보세요."));
      try {
        showLine(index);
        const line = new window.SpeechSynthesisUtterance(el(index ? "panel" : "host").value.trim());
        narration.line = line;
        line.voice = voice;
        line.lang = voice.lang;
        line.volume = volume;
        line.onend = () => {
          if (narration?.line !== line) return;
          narration.line = null;
          if (index === 0) speak(1);
          else finishReading(true);
        };
        line.onerror = () => { if (narration?.line === line) failure(); };
        window.speechSynthesis.speak(line);
      } catch { failure(); }
    }
    el("read").onclick = () => {
      if (narration) return finishReading(true);
      if (!current() || mode !== "studio" || el("read").disabled || !voices().length) return;
      const synth = window.speechSynthesis;
      if (synth.speaking || synth.pending) return script(t("Another voice is playing.", "다른 음성을 읽고 있어요."));
      narration = { resume: interrupt(), line: null };
      script();
      speak(0);
    };
    el("next").onclick = () => showLine(nextLine);
    el("host").oninput = el("panel").oninput = () => {
      el("line").hidden = true;
      nextLine = 0;
      script();
    };
    try {
      window.speechSynthesis?.addEventListener?.("voiceschanged", () => {
        if (dialog.open && mode === "studio") script();
      });
    } catch {
      // Browsers that block speech still allow stepping through the script.
    }

    function device(check, outcome) {
      const sound = check === "audio";
      const available = supported(check);
      const running = checking?.id === check;
      for (const id of ["audio", "run"]) {
        el(id).disabled = !supported(id) || Boolean(checking && checking.id !== id);
      }
      put(check, running ? t("Stop check", "점검 중지")
        : sound ? t("Check audio", "오디오 점검") : t("Check connection", "무음 연결 점검"));
      const network = t("On Mac, check the browser under System Settings → Privacy & Security → Local Network.",
        "Mac 시스템 설정 → 개인정보 보호 및 보안 → 로컬 네트워크에서 브라우저의 허용 상태를 확인하세요.");
      const statuses = {
        idle: t("Ready to check", "점검 전"),
        busy: sound ? t("Reading the test stream…", "오디오 신호 확인 중…") : t("Connecting in this tab…", "이 탭에서 연결 중…"),
        finding: t("Looking for connection addresses…", "연결 주소를 찾고 있어요…"),
        connecting: t("Trying the addresses…", "찾은 주소로 연결하고 있어요…"),
        reconnecting: t("Temporarily disconnected. Waiting to reconnect…", "연결이 잠시 끊겨 복구를 기다리고 있어요…"),
        echo: t("Waiting for a data reply…", "연결됐어요. 데이터 응답을 기다리고 있어요…"),
        receiving: t("Checking audio in both directions…", "데이터가 돌아왔어요. 양방향 오디오를 확인하고 있어요…"),
        passed: sound ? t("Test signal received", "오디오 신호 수신 확인")
          : t("Audio packets received both ways and data echoed", "양방향 무음 패킷과 데이터 왕복 확인"),
        cancelled: t("Stopped", "점검 중지됨"),
        gathering: t("No connection address was found. ", "연결 주소를 찾지 못했어요. ") + network,
        unreachable: t("Could not establish the first connection. ", "이 탭에서 첫 연결을 맺지 못했어요. ") + network,
        signalling: t("The browser rejected a connection address.", "브라우저가 연결 주소를 받아들이지 않았어요."),
        disconnected: t("The connection was lost and did not recover.", "연결이 끊긴 뒤 복구되지 않았어요. 다시 점검해 주세요."),
        media: t("Data returned, but two-way audio was not verified.", "데이터는 도착했지만 양방향 오디오는 확인하지 못했어요."),
        timeout: sound ? t("No audio signal received in time.", "제한 시간 안에 오디오 신호를 받지 못했어요.")
          : t("No data reply in time.", "제한 시간 안에 데이터 응답을 받지 못했어요."),
        failed: t("Could not complete this check.", "점검을 마치지 못했어요."),
      };
      const result = sound ? "audio-result" : "result";
      el(result).dataset.state = !available ? "unsupported" : running ? "busy" : outcome;
      put(result, available ? statuses[outcome] : t("Unavailable in this browser", "이 브라우저에서 지원하지 않아요."));
      if (mode === "device" && current() && outcome !== "cancelled") {
        el(result).scrollIntoView({ block: "nearest" });
      }
    }

    function cancelCheck() {
      if (!checking) return;
      const { id, controller } = checking;
      checking = null;
      controller.abort();
      device(id, "cancelled");
    }

    async function startCheck(id) {
      if (checking?.id === id) return cancelCheck();
      if (checking || !current() || mode !== "device" || !supported(id)) return;
      const run = checking = { id, controller: new AbortController() };
      device(id, "busy");
      const progress = stage => { if (checking === run) device(id, stage); };
      let outcome;
      try {
        outcome = id === "audio" ? await window.RadioLivePeer.checkAudio(run.controller.signal)
          : await window.RadioLivePeer.check(run.controller.signal, progress);
      } catch { outcome = "failed"; }
      if (checking !== run) return;
      checking = null;
      device(id, outcome);
    }
    el("audio").onclick = () => startCheck("audio");
    el("run").onclick = () => startCheck("run");

    function select(next) {
      if (next === mode) return;
      read?.abort();
      read = null;
      finishReading(true);
      cancelCheck();
      mode = next;
      for (const [id, panel] of Object.entries(modes)) {
        el(id).setAttribute("aria-pressed", String(next === id));
        el(panel).hidden = next !== id;
      }
      if (mode === "listener") void refresh();
      if (mode === "studio") script();
    }
    for (const [id, button] of Object.entries(entries)) {
      el(id).onclick = () => select(id);
      button.onclick = () => openTool(id);
    }
    function dismiss(leaving = false) {
      read?.abort();
      read = null;
      facts = null;
      finishReading(!leaving);
      cancelCheck();
      mode = null;
      if (dialog.open) dialog.close();
      for (const name of ["query", "note", "host", "panel"]) el(name).value = "";
      put("line", "");
    }
    function openTool(id) {
      if (!target || entries[id].hidden || dialog.open || inCall() || channel() !== target.id) return;
      window.RadioListening?.closePanel();
      labels();
      put("channel", target.name);
      el("host").value = t("What do you listen to while you cook?", "저녁을 준비할 때 어떤 음악을 틀어요?");
      el("panel").value = t("Something quiet, until the onions start sizzling.", "처음엔 잔잔한 곡을 틀어요. 양파를 볶기 시작하면 다 묻히더라고요.");
      nextLine = 0;
      el("line").hidden = true;
      device("audio", "idle");
      device("run", "idle");
      dialog.showModal();
      select(id);
      el(id).focus();
    }
    dialog.onkeydown = event => {
      if (event.repeat && event.key === "Enter" && event.target.tagName === "BUTTON") event.preventDefault();
    };
    el("dismiss").onclick = () => dismiss();
    dialog.oncancel = event => { event.preventDefault(); dismiss(); };
    document.addEventListener("visibilitychange", () => {
      if (document.hidden) {
        cancelCheck();
        finishReading(false);
      }
    });
    window.addEventListener("pagehide", () => dismiss(true));

    function labels() {
      put("title", t("Radio tools", "방송국 도구"));
      put("dismiss", t("Close", "닫기"));
      put("about", t("These tools use neither the microphone nor the OpenAI API.", "마이크와 OpenAI API를 쓰지 않아요."));
      for (const [id, button] of Object.entries(entries)) put(id, button.textContent);
      put("refresh", t("Refresh", "새로고침"));
      put("now-label", t("On air", "지금"));
      put("last-label", t("Previous", "직전"));
      put("query-label", t("Requested song", "신청곡"));
      put("note-label", t("Message (optional)", "사연 (선택)"));
      put("apply", t("Review in request form", "신청 화면으로 옮기기"));
      put("example", t("Edit two lines of a sample conversation. Only this tab plays them.",
        "두 사람의 대사를 고쳐 보세요. 이 탭에서만 들려요."));
      put("host-label", t("Host", "진행자"));
      put("panel-label", t("Guest", "패널"));
      put("next", t("Next line", "한 줄씩 보기"));
      put("config-label", t("AI voice", "AI 음성 대화"));
      put("mic-label", t("Microphone", "마이크"));
      put("mic", navigator.mediaDevices?.getUserMedia ? t("Supported, permission untested", "기능 지원 · 권한 미확인")
        : t("Unavailable", "기능 미지원"));
      put("audio-label", t("Browser audio", "브라우저 오디오"));
      put("limit", t("Neither check tests your mic, speakers or account. Only the connection check may prompt for local network access.",
        "마이크·스피커와 계정은 검사하지 않아요. 연결 점검 때만 로컬 네트워크 권한을 물을 수 있어요."));
    }
    return {
      configure(state, next) {
        const enabled = Boolean(next) && ["preview", "ready", "configuration"].includes(state);
        if (!enabled || target?.id !== next.id) dismiss(true);
        target = next;
        for (const button of Object.values(entries)) button.hidden = !enabled;
        entries.listener.textContent = t("Songs & requests", "곡과 사연");
        entries.studio.textContent = t("Read script", "대본 연습");
        entries.device.textContent = t("Device check", "기기 점검");
        // A poll may discover a new paid configuration while someone is typing.
        if (enabled) put("config", state === "ready" ? t("Station configured", "방송국 설정 완료")
          : state === "configuration" ? t("Check openai-live.toml and its permissions", "openai-live.toml 내용과 파일 권한 확인 필요")
          : t("Not configured at this station", "방송국에서 설정하지 않음"));
      },
      busy: () => Boolean(narration),
      active: () => dialog.open,
      reading(value) {
        reading = value;
        if (current() && mode === "listener") void refresh();
      },
    };
  }

  window.RadioLivePreview = { bind };
})();
