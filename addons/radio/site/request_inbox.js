// The browser knows its private submission IDs. The station knows which
// recording answered each request, including a reply withdrawn after airing.
(() => {
  "use strict";

  const PAGE = 5;
  const CHECK_MS = 15000;
  const replayId = value => typeof value === "string" && /^[a-f0-9]{64}$/.test(value);
  const instant = value => Number.isFinite(value) && Number.isFinite(new Date(value * 1000).getTime());

  function valid(row) {
    if (row === null) return true; // No receipt on this channel.
    if (typeof row?.query !== "string" || !instant(row.created_at)) return false;
    const { kind, started_at: start, ended_at: end, replay } = row;
    const segment = kind === "track" || kind === "voice";
    switch (row.state) {
      case "received": case "replied": case "dismissed": case "unknown":
        return kind === null && start === null && end === null && replay === null;
      case "queued":
        return segment && start === null && end === null && replay === null;
      case "playing":
        return segment && instant(start) && end === null && replay === null;
      case "finished": case "interrupted":
        return segment && instant(start) && instant(end) && end >= start && (replay === null ||
          (row.state === "finished" && kind === "voice" && replayId(replay?.programme_id) && replayId(replay.segment_id)));
      default:
        return false;
    }
  }

  async function progress(channel, entries, signal) {
    const ids = entries.map(item => item.id);
    if (!ids.every(id => typeof id === "string" && /^[a-f0-9]{32}$/.test(id))) throw new Error("Invalid receipt");
    const response = await fetch("/request/status", {
      method: "POST", credentials: "same-origin", mode: "same-origin", redirect: "error",
      cache: "no-store", signal, headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ channel, submission_ids: ids }),
    });
    if (!response.ok) throw new Error("Inbox unavailable");
    const page = await response.json();
    if (page.channel !== channel || !Array.isArray(page.items) || page.items.length !== ids.length
        || !page.items.every(valid)) throw new Error("Unrecognised inbox response");
    return page.items;
  }

  function bind({ t, channel, date, replay }) {
    const el = name => document.getElementById("inbox-" + name);
    const card = document.getElementById("request-inbox");
    const shortcut = document.getElementById("my-requests");
    const list = el("items"), status = el("status"), question = el("question");
    const receipts = window.RadioRequestReceipts;
    const answers = new WeakMap();
    let selected, locale, operation, timer;
    let offset = 0;

    function label(row) {
      if (row === null) return t("Unconfirmed", "접수 미확인");
      const song = row.kind === "track";
      switch (row.state) {
        case "received": return t("Received", "접수됨");
        case "queued": return song ? t("Song queued", "선곡 대기") : t("Preparing reply", "답변 준비 중");
        case "playing": return song ? t("Song on air", "신청곡 방송 중") : t("Reply on air", "사연 답변 중");
        case "finished": return song ? t("Song aired", "신청곡 방송 완료") : t("Reply aired", "사연 답변 완료");
        case "interrupted": return t("Interrupted", "방송 중단");
        case "dismissed": return t("Closed", "신청 마감");
        case "replied": return t("Answered off air", "답변 완료 · 방송 기록 없음");
        case "unknown": return t("Status unavailable", "상태 확인 불가");
      }
    }

    function element(tag, name, text) {
      const node = document.createElement(tag);
      node.className = name;
      node.textContent = text;
      return node;
    }

    function item(row, entry) {
      const li = document.createElement("li");
      li.dataset.state = row?.state ?? "unconfirmed";
      const meta = element("div", "inbox-meta", "");
      const sent = row === null ? entry.at / 1000 : row.created_at;
      const at = element("time", "", date(sent));
      at.dateTime = new Date(sent * 1000).toISOString();
      meta.append(element("span", "inbox-state", label(row)), at);
      li.append(meta);
      if (row === null) {
        li.append(element("small", "", t("Refresh to check without sending again.", "새로고침하면 다시 보내지 않고 확인합니다.")));
        return li;
      }
      li.append(element("h4", "", row.query));
      if (row.started_at !== null) {
        const until = row.ended_at === null ? "" : " – " + date(row.ended_at, true);
        li.append(element("div", "inbox-airtime", t("On air · ", "방송 · ") + date(row.started_at, true) + until));
      }
      if (row.replay && replay) {
        const listen = element("button", "btn-primary inbox-replay", t("Replay this reply", "이 대목 다시 듣기"));
        listen.type = "button";
        answers.set(listen, row.replay.segment_id);
        listen.addEventListener("click", () => play(row.replay, listen));
        li.append(listen);
      }
      return li;
    }

    function cancel() {
      clearTimeout(timer);
      operation?.abort();
      operation = null;
      list.setAttribute("aria-busy", "false");
    }

    function begin() {
      cancel();
      operation = new AbortController();
      list.setAttribute("aria-busy", "true");
      return operation.signal;
    }

    const visible = () => card.open && selected && !document.hidden;

    function finish(signal, follow) {
      if (signal.aborted) return;
      operation = null;
      list.setAttribute("aria-busy", "false");
      if (follow && visible()) timer = setTimeout(() => refresh(true), CHECK_MS);
    }

    async function play(target, button) {
      if (!question.hidden || button.disabled) return;
      const signal = begin();
      status.textContent = t("Checking the recording…", "녹음을 확인하고 있어요.");
      let missing = false;
      try {
        const opened = await replay.reply(target, signal);
        missing = opened === false;
        if (!signal.aborted) status.textContent = "";
      } catch (error) {
        missing = error.status === 404;
        if (!signal.aborted) status.textContent = t("Could not load the recording.", "녹음을 불러오지 못했습니다.");
      } finally {
        if (missing && !signal.aborted) {
          button.remove();
          status.textContent = t("This reply is no longer available.", "더 이상 다시 들을 수 없는 답변입니다.");
          status.focus();
        }
        finish(signal, true);
      }
    }

    function display(rows, entries) {
      // An automatic refresh can move or withdraw the focused reply.
      const focused = answers.get(document.activeElement);
      const next = rows.map((row, i) => item(row, entries[i]));
      list.replaceChildren(...next);
      if (focused) {
        const same = [...list.querySelectorAll("button")].find(button => answers.get(button) === focused);
        (same ?? el("refresh")).focus({ preventScroll: true });
      }
    }

    async function refresh(automatic = false) {
      if (!visible() || !question.hidden) return;
      const signal = begin();
      let local, follow = false;
      try {
        if (!automatic) status.textContent = t("Checking requests…", "신청 내역을 확인하고 있어요.");
        local = await receipts.page(selected, offset, PAGE);
        if (signal.aborted) return;
        if (offset && !local.entries.length) {
          offset = 0;
          return refresh();
        }
        el("footer").hidden = !local.total;
        el("pages").hidden = local.total <= PAGE;
        el("newer").disabled = !offset;
        el("older").disabled = offset + PAGE >= local.total;
        el("page").textContent = `${1 + offset / PAGE} / ${Math.ceil(local.total / PAGE)}`;
        if (!local.total) {
          list.replaceChildren();
          status.textContent = t("No requests from this browser on this channel.", "이 브라우저에서 이 채널에 보낸 신청이 없습니다.");
          return;
        }
        const rows = await progress(selected, local.entries, signal);
        if (signal.aborted) return;
        status.textContent = "";
        display(rows, local.entries);
        follow = true;
      } catch {
        if (signal.aborted) return;
        list.replaceChildren();
        status.textContent = local
          ? t("Could not check the station. Refresh to retry.", "방송국에 연결하지 못했습니다. 새로고침해 주세요.")
          : t("Could not read this browser’s storage.", "이 브라우저의 저장소를 읽지 못했습니다.");
      } finally {
        finish(signal, follow);
      }
    }

    function confirmClear(ask) {
      question.hidden = !ask;
      el("clear").setAttribute("aria-expanded", String(ask));
      el("clear").disabled = ask;
      el("confirm").disabled = el("cancel").disabled = false;
      if (ask) {
        cancel();
        el("cancel").focus();
      }
    }

    function reset() {
      cancel();
      confirmClear(false);
      offset = 0;
      status.textContent = selected ? "" : t("Waiting for a channel…", "채널을 확인하고 있어요.");
      list.replaceChildren();
      el("pages").hidden = el("footer").hidden = true;
      if (visible()) refresh();
    }

    function configure(name) {
      el("channel").textContent = name || channel();
      const language = t("en", "ko");
      if (locale === language && selected === channel()) return;
      locale = language;
      selected = channel();
      shortcut.textContent = el("title").textContent = t("My requests", "내 신청함");
      el("refresh").textContent = t("Refresh", "새로고침");
      el("refresh").disabled = !selected;
      el("local").textContent = t("Only this browser", "이 브라우저의 내역");
      el("clear").textContent = t("Clear history", "내역 지우기");
      el("newer").textContent = t("Newer", "최근 신청");
      el("older").textContent = t("Older", "이전 신청");
      el("warning").textContent = t(
        "Clear this channel’s history in this browser? Requests stay at the station. Pending IDs stay for safe retries.",
        "이 브라우저에서 이 채널의 내역을 지울까요? 방송국에 보낸 신청과 중복 전송을 막는 미확인 신청 번호는 남습니다.",
      );
      el("cancel").textContent = t("Cancel", "취소");
      el("confirm").textContent = t("Clear", "지우기");
      reset();
    }

    // Other tabs only need the channel whose entries changed.
    const invalidate = name => { if (selected === name) reset(); };
    let updates;
    if (window.BroadcastChannel) {
      try {
        updates = new BroadcastChannel("radio-receipt-change");
        updates.onmessage = event => invalidate(event.data);
      } catch {
        // Some privacy settings allow IndexedDB but isolate channels.
        window.addEventListener("focus", reset);
      }
    }
    const changed = name => {
      updates?.postMessage(name);
      invalidate(name);
    };
    el("confirm").addEventListener("click", async () => {
      if (operation || question.hidden) return;
      const signal = begin();
      const name = selected;
      el("cancel").disabled = el("confirm").disabled = true;
      try {
        await receipts.clear(name);
        const restore = !signal.aborted;
        changed(name);
        if (restore) el("refresh").focus();
      } catch {
        if (signal.aborted) return;
        finish(signal, false);
        el("cancel").disabled = el("confirm").disabled = false;
        status.textContent = t("Could not clear history.", "내역을 지우지 못했습니다.");
      }
    });
    el("clear").addEventListener("click", () => confirmClear(true));
    el("cancel").addEventListener("click", () => {
      confirmClear(false);
      el("clear").focus();
      refresh();
    });
    el("refresh").addEventListener("click", () => refresh());
    function turn(delta) {
      if (operation || !question.hidden) return;
      offset += delta;
      refresh();
    }
    el("newer").addEventListener("click", () => turn(-PAGE));
    el("older").addEventListener("click", () => turn(PAGE));
    shortcut.addEventListener("click", () => {
      card.open = true;
      el("heading").focus({ preventScroll: true });
      card.scrollIntoView({ block: "start" });
    });
    card.addEventListener("toggle", reset);
    document.addEventListener("visibilitychange", reset);
    configure();
    card.hidden = shortcut.hidden = false;
    return { configure, changed };
  }

  window.RadioRequestInbox = { bind };
})();
