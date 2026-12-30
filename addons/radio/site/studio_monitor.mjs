import { returnFeed } from "./return.mjs";

// Paint acknowledgements are cumulative across screens. Publishing a playlist
// never counts as a viewer, playback, or proof of audible sound.
export function outputMonitor(t) {
  const $ = id => document.getElementById(id);
  const monitor = returnFeed(t);
  const enable = $("hls-enable");
  const separate = $("separate-jpeg");
  const encoderState = $("encoder-state");
  const availableWorker = typeof Worker === "function" && typeof createImageBitmap === "function"
    && typeof OffscreenCanvas === "function" && typeof OffscreenCanvas.prototype.convertToBlob === "function";
  let fullHD = false;
  function offerWorker() {
    const visible = fullHD && enable.checked && availableWorker;
    $("encoder-choice").hidden = !visible;
    if (!visible) separate.checked = false;
  }
  enable.onchange = offerWorker;

  const sample = $("sample");
  const result = $("sample-result");
  let selection, pending;

  function clearSample() {
    selection = null;
    pending?.abort();
    pending = null;
    // Between a cut and the next status response keep the operator's
    // focus. The click handler will have no active selection to measure.
    sample.setAttribute("aria-disabled", "true");
    result.textContent = "";
    result.removeAttribute("data-signal");
    delete result.dataset.reason;
  }

  function approvalChanged() {
    result.dataset.reason = "approval";
    result.textContent = t("The channel's approval changed. Check the input again.",
      "채널의 송출 승인이 바뀌었습니다. 입력을 다시 점검하세요.");
  }

  function levels(data) {
    const peak = value => value === null ? t("silent", "무음") : value.toFixed(1) + " dBFS";
    const [left, right] = data.peak_dbfs;
    const values = right === undefined ? peak(left)
      : t("L ", "좌 ") + peak(left) + t(" · R ", " · 우 ") + peak(right);
    const end = data.sound === "ended" ? t(" · recording ended", " · 녹음 끝") : "";
    return t("Input peak at +", "입력 피크 · 시작 +") + (data.offset / data.sample_rate).toFixed(2)
      + t(" s for ", "초에서 ") + (data.frames / data.sample_rate).toFixed(2) + t(" s · ", "초 · ") + values + end;
  }

  sample.onclick = async () => {
    if (!selection || pending) return;
    if (performance.now() >= selection.cut) return clearSample();
    const { channel, segment, revision } = selection;
    const controller = new AbortController();
    pending = controller;
    const timeout = setTimeout(() => controller.abort(), 8000);
    // Keep keyboard focus while the outstanding request owns the button.
    sample.setAttribute("aria-disabled", "true");
    result.removeAttribute("data-signal");
    delete result.dataset.reason;
    result.textContent = t("Measuring input…", "입력 확인 중…");
    try {
      const response = await fetch("/studio/signal?ch=" + encodeURIComponent(channel), {
        cache: "no-store", signal: controller.signal, headers: { "X-Studio-Check": "input" },
      });
      if (pending !== controller) return;
      if (!response.ok) {
        switch (response.status) {
          case 403:
            result.textContent = t("Check the channel's HLS approval.", "이 채널의 HLS 송출 승인을 확인하세요.");
            return;
          case 409:
            result.textContent = t("Another check or sender is active, or the item changed. Try again.",
              "다른 점검이나 송출이 진행 중이거나 편성이 바뀌었습니다. 다시 시도하세요.");
            return;
          case 503:
            result.textContent = t("The decoder did not respond. Check FFmpeg and try again.",
              "디코더가 응답하지 않습니다. FFmpeg를 확인하고 다시 시도하세요.");
            return;
          default: throw new Error();
        }
      }
      const data = await response.json();
      if (pending !== controller) return;
      if (performance.now() >= selection.cut) return clearSample();
      if (data.channel !== channel || data.segment !== segment) throw new Error();
      if (data.input_revision !== revision) return approvalChanged();
      result.textContent = data.peak_dbfs ? levels(data) : sound(data.sound);
      result.toggleAttribute("data-signal", data.sound === "air" && data.peak_dbfs.every(v => v !== null));
    } catch {
      if (pending === controller) result.textContent = t("Could not check this item. Check the channel and try again.",
        "현재 입력을 점검하지 못했어요. 채널과 편성을 확인한 뒤 다시 시도하세요.");
    } finally {
      clearTimeout(timeout);
      if (pending === controller) {
        pending = null;
        sample.removeAttribute("aria-disabled");
      }
    }
  };

  const size = p => p.width + " × " + p.height + " · " + p.fps + " fps · "
    + (p.channels === 2 ? t("Stereo", "스테레오") : t("Mono", "모노"));

  function offer(mode, picture, programme, revision, cut) {
    $("hls-profile").textContent = picture ? size(picture) : "";
    const available = mode === "available";
    fullHD = available && picture?.height === 1080;
    offerWorker();
    const { channel, segment, start, until } = programme;
    const key = JSON.stringify([channel, segment, start, until, revision]);
    if (!available || performance.now() >= cut) {
      clearSample();
    } else if (key !== selection?.key) {
      const changed = selection?.channel === channel && selection.segment === segment
        && selection.revision !== revision && (pending || result.dataset.reason === "approval");
      clearSample();
      selection = { key, channel, segment, revision, cut };
      sample.removeAttribute("aria-disabled");
      if (changed) approvalChanged();
    } else {
      selection.cut = cut;
    }
    $("hls-choice").hidden = !available;
    $("hls-help").hidden = false;
    $("hls-disabled").hidden = available;
    if (available) return;
    enable.checked = false;
    switch (mode) {
      case "off":
        $("hls-disabled").textContent = t(
          "Add this channel to studio-output.toml in the radio data directory.",
          "방송국 데이터 폴더의 studio-output.toml에 이 채널을 등록하세요.");
        break;
      case "no_encoder":
        $("hls-disabled").textContent = t("Configure FFmpeg with libx264 and AAC.", "libx264와 AAC를 지원하는 FFmpeg를 설정하세요.");
        break;
      default:
        $("hls-disabled").textContent = t("Check studio-output.toml (0600). An invalid entry disables HLS on every channel.",
          "studio-output.toml 형식과 파일 권한(0600)을 확인하세요. 한 항목이라도 잘못되면 모든 채널의 HLS가 정지합니다.");
    }
  }

  function sound(state) {
    switch (state) {
      case "none": return t("Silent · no eligible station recording", "무음 · 대상 녹음 없음");
      case "air": return t("Approved recording in encoder", "승인 녹음 인코딩 중");
      case "ended": return t("Silent · recording ended", "무음 · 녹음 끝");
      case "unapproved": return t("Silent · recording not approved", "무음 · 미승인 녹음");
      case "unreadable": return t("Silent · cannot read recording", "무음 · 녹음 읽기 실패");
      default: return t("Unknown audio state", "음성 상태 확인 불가");
    }
  }

  function history(output) {
    const panel = $("silences");
    const log = output?.silence_history;
    // A later request from this socket omits an unchanged snapshot.
    if (output && !log) return;
    panel.hidden = !log?.recent.length;
    const save = $("silence-save");
    if (panel.hidden) {
      panel.open = false;
      save.removeAttribute("href");
      $("silence-list").replaceChildren();
      $("silence-count").textContent = "";
      return;
    }
    const { fps } = output;
    const label = t("Silent input · latest ", "입력 무음 · 최근 ");
    $("silence-count").textContent = label + log.recent.length + " / " + log.completed + t(" intervals", "구간");
    function time(seconds, text) {
      const value = document.createElement("time");
      value.dateTime = "PT" + seconds.toFixed(3) + "S";
      value.textContent = text;
      return value;
    }
    const pad = value => String(value).padStart(2, "0");
    $("silence-list").replaceChildren(...log.recent.map(({ start_frame: start, end_frame: end, state }) => {
      const item = document.createElement("li");
      item.dataset.state = state;
      const seconds = start / fps, length = (end - start) / fps;
      const position = pad(Math.floor(seconds / 3600)) + ":" + pad(Math.floor(seconds / 60) % 60)
        + ":" + (seconds % 60).toFixed(3).padStart(6, "0");
      const description = document.createElement("span");
      description.textContent = state === "slate" ? t("Colour bars", "컬러바")
        : state === "cut" ? t("Picture and audio cues differ", "화면과 음성 구간 불일치")
        : state === "air" ? t("Zero samples on approved input", "승인 녹음 입력 무음")
        : sound(state);
      item.append(time(seconds, position), time(length, length.toFixed(3) + " s"), description);
      return item;
    }));
    const record = { fps, ...log };
    save.href = "data:application/json;charset=utf-8," + encodeURIComponent(JSON.stringify(record, null, 2));
  }

  let lastWindow;
  function stereoInput(output) {
    const panel = $("stereo-input");
    const reading = output?.playlists ? output.stereo_input : undefined;
    const feed = reading && output.playlists.radio;
    if (lastWindow?.feed === feed && lastWindow?.end === reading?.end_frame) return;
    // A quiet pause in speech tells us nothing about recovery. Carry the
    // last warning only across contiguous windows on the same live feed.
    // The nearest nonzero peaks at the threshold are −60.2 and −59.9 dBFS.
    const pause = reading && output.sound === "air" && lastWindow?.feed === feed
      && lastWindow.end + output.fps / 2 === reading.end_frame
      && reading.peak_dbfs.slice(0, 2).every(v => v === null || v < -60);
    const low = pause ? lastWindow.low : reading?.low;
    lastWindow = reading && { feed, end: reading.end_frame, low };
    panel.hidden = !reading;
    const channels = { left: t("Left", "왼쪽"), right: t("Right", "오른쪽"), mono: t("Mono", "모노") };
    Object.keys(channels).forEach((id, i) => {
      const level = reading?.peak_dbfs[i];
      $("peak-" + id).value = level ?? -96;
      $("level-" + id).textContent = !reading ? "" : level === null ? t("Silent", "무음") : level.toFixed(1);
    });
    const message = low
      ? t("Last signal · ", "최근 신호 · ") + channels[low] + t(" input below −60 dBFS", " 입력이 −60 dBFS 미만입니다")
      : "";
    const banner = $("low-input");
    if (banner.textContent !== message) banner.textContent = message;
    const last = reading?.last_low;
    $("low-history").textContent = last
      ? t("Low input · ", "낮은 입력 · ") + reading.low_windows + t(" windows · last ", "구간 · 최근 ")
        + channels[last.input] + " " + (last.end_frame / output.fps - .5).toFixed(1)
        + "–" + (last.end_frame / output.fps).toFixed(1) + " s"
      : "";
  }

  function show(data) {
    monitor(data?.output?.playlists);
    $("delivery").hidden = !data;
    const output = data?.output;
    history(output);
    $("hls").hidden = !output;
    stereoInput(output);
    const links = output?.playlists;
    $("hls-links").hidden = !links;
    for (const name of ["tv", "radio"]) {
      const a = $("hls-" + name);
      if (!links) a.removeAttribute("href");
      else if (a.getAttribute("href") !== links[name]) a.setAttribute("href", links[name]);
    }
    if (!data) return;
    for (const field of ["accepted", "painted", "skipped"]) $(field).textContent = data[field].toLocaleString();
    $("rate").textContent = data.elapsed_ms ? (data.accepted * 1000 / data.elapsed_ms).toFixed(1) + " fps" : "–";
    $("paint-age").textContent = data.last_paint_ms === null
      ? t("Waiting for a screen to draw a frame.", "아직 수신기가 표시한 화면이 없습니다.")
      : t("Last confirmation ", "마지막 표시 확인 ") + (data.last_paint_ms / 1000).toFixed(1)
        + t(" s ago · frame to ACK ", "초 전 · 접수부터 확인까지 ") + data.paint_delay_ms + " ms";
    $("jpeg-size").textContent = data.jpeg_limit_bytes
      ? t("Largest accepted JPEG ", "가장 큰 접수 화면 ") + (data.largest_jpeg_bytes / 1024).toFixed(1)
        + " / " + data.jpeg_limit_bytes / 1024 + " KiB" : "";
    if (!output) return;
    const state = $("hls-state");
    let status;
    switch (output.state) {
      case "starting": status = t("Encoding", "인코딩 준비 중"); break;
      case "live": status = t("Playlists ready", "재생목록 준비됨"); break;
      case "revoked": status = t("Approval changed", "승인 변경으로 중단"); break;
      case "failed": status = t("Encoder failed", "인코더 오류로 중단"); break;
      default: status = t("Unavailable", "사용 불가");
    }
    if (state.textContent !== status) state.textContent = status;
    state.dataset.state = output.state;
    $("signal-meter").hidden = !links;
    if (links) {
      const peak = output.pcm_peak_dbfs;
      $("hls-peak").value = peak ?? -60;
      $("hls-level").textContent = peak === null
        ? t("Silent ", "무음 ") + (output.silent_ms / 1000).toFixed(1) + " s"
        : peak.toFixed(1) + " dBFS";
    }
    const audio = $("hls-sound");
    audio.textContent = links ? sound(output.sound) : "";
    if (links) audio.dataset.sound = output.sound;
    else delete audio.dataset.sound;
    const interval = $("hls-interval");
    const last = output.last_interval;
    interval.hidden = !links || !last;
    if (links && last) {
      const text = t("Last ", "직전 ") + last.seconds + t(" s · new ", "초 · 새 화면 ") + last.fresh
        + t(" · repeated ", " · 반복 ") + last.held + t(" · colour bars ", " · 컬러바 ") + last.slate
        + t(" · silent blocks ", " · 무음 블록 ") + last.silent;
      if (interval.textContent !== text) interval.textContent = text;
    }
    $("hls-stats").textContent = size(output) + t(" · total ", " · 누적 ") + output.frames + t(" frames", "프레임")
      + t(" · repeated ", " · 반복 ") + output.held_frames
      + (output.frames ? " (" + (100 * output.held_frames / output.frames).toFixed(1) + "%)" : "")
      + t(" · input cap ", " · 입력 상한 ") + output.input_fps_limit + " fps"
      + t(" · reductions ", " · 감속 ") + output.input_reductions
      + t(" · late input (now / max) ", " · 입력 지연(현재 / 최대) ")
      + output.encoder_late_ms + " / " + output.max_encoder_late_ms + " ms"
      + (output.cue_advance_ms && output.sound === "air"
        ? t(" · audio advanced to first picture ", " · 첫 화면에 맞춰 소리를 앞당긴 시간 ") + output.cue_advance_ms + " ms" : "")
      + t(" · colour bars ", " · 컬러바 ") + output.slate_frames
      + t(" · silent blocks ", " · 무음 블록 ") + output.silent_blocks;
  }

  return {
    offer, show, clearSample,
    selected: () => !enable.disabled && enable.checked && !$("hls-choice").hidden,
    separate: () => !$("encoder-choice").hidden && !separate.disabled && separate.checked,
    encoding(mode) {
      encoderState.hidden = false;
      encoderState.dataset.mode = mode;
      encoderState.textContent = mode === "separate"
        ? t("JPEG worker active", "별도 스레드에서 영상 변환 중")
        : t("JPEG worker unavailable. Continuing on the main thread.", "별도 변환을 사용할 수 없어 기본 방식으로 송출을 계속합니다.");
    },
    lock(locked) {
      separate.disabled = locked;
      enable.disabled = locked;
      $("input-check").hidden = locked;
      if (locked) clearSample();
    },
    reset() {
      clearSample();
      enable.checked = false;
      fullHD = false;
      offerWorker();
      encoderState.hidden = true;
      delete encoderState.dataset.mode;
      encoderState.textContent = "";
      $("hls-choice").hidden = $("hls-help").hidden = true;
      show(null);
    },
  };
}
