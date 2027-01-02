/* Past programmes, the spoken lines only. A song plays through the listener's
   own account, so a replay names it in its place and goes on to the next line. */
(function () {
  "use strict";

  // One missing recording is skipped. Two in a row mean the station cannot be reached.
  const MISSES = 2;
  const LIST_FRESH_MS = 60000;
  const publicId = id => typeof id === "string" && /^[a-f0-9]{64}$/.test(id);

  // Anchor every line. A withdrawal must not slide the next speaker into a link.
  function three(items, at) {
    if (at < 0 || at + 2 >= items.length || items[at]?.starts_exchange !== true) return null;
    const lines = items.slice(at, at + 3);
    if (!lines.every((item, i) => item?.kind === "voice" && item.is_panel === (i === 1)
        && publicId(item.id) && item.audio_url === `/replays/voice/${item.id}.mp3`)) return null;
    if (new Set(lines.map(item => item.id)).size !== 3) return null;
    return lines;
  }

  function create({ parts, words, fetchJson, channel, level, fillRow, songRow, face, onStart, onEnd,
                    busy = () => false, dismiss = () => {} }) {
    const { audio, deck, title, status, lines, pause, back, next, close, card, list, picks } = parts;
    let run = null;
    let misses = 0;
    let asked = 0;
    let known = null;
    let chosen = null;
    let openDay = null;
    let invitation = null;

    const query = () => (channel() ? `?ch=${encodeURIComponent(channel())}` : "");
    const spoken = (from, step) => {
      let at = from;
      while (run.items[at] && run.items[at].kind !== "voice") at += step;
      return run.items[at] ? at : -1;
    };

    function relevel() {
      const now = level();
      audio.volume = now;
      // A phone may ignore the volume above.
      audio.muted = now === 0;
    }

    function show() {
      deck.hidden = !run;
      if (parts.share) parts.share.hidden = !excerptLink();
      if (!run) return;
      title.textContent = words.programme(run.programme);
      pause.textContent = audio.paused ? words.play : words.pause;
      back.hidden = next.hidden = run.reply;
      back.disabled = run.at <= 0 || spoken(run.at - 1, -1) < 0;
      next.disabled = spoken(run.at + 1, 1) < 0;
      run.rows.forEach((row, i) => {
        row.classList.toggle("is-current", i === run.at);
        if (i === run.at) row.setAttribute("aria-current", "true");
        else row.removeAttribute("aria-current");
      });
      // Scrolls the list alone. scrollIntoView would move the page as well.
      const row = run.rows[run.at];
      if (row) lines.scrollTop = Math.max(0, row.offsetTop - lines.offsetTop - lines.clientHeight / 3);
    }

    function start(at) {
      const mine = run;
      const item = mine.items[at];
      mine.at = at;
      // A listener selecting a URL must not race the next voice.
      if (parts.link?.value && parts.link.value !== excerptLink()) clearLink();
      status.textContent = "";
      relevel();
      audio.src = item.audio_url;
      setMediaKeys(item);
      Promise.resolve(audio.play()).catch((error) => {
        // A newer line replaces the load of this one; that is not a failure.
        if (run !== mine || mine.at !== at || error?.name !== "NotAllowedError") return;
        status.textContent = words.tap;
        show();
      });
      show();
    }

    function move(step, automatic = false) {
      if (!run) return;
      if (!automatic) asked += 1;
      const at = spoken(run.at + step, step);
      if (at >= 0) start(at);
      else if (step > 0) stop({ keepCopy: automatic });
    }

    function toggle() {
      if (!run) return;
      asked += 1;
      // A recording that failed to load may still say it is playing.
      if (audio.error) start(run.at);
      else if (!audio.paused) audio.pause();
      else Promise.resolve(audio.play()).catch(() => { status.textContent = words.tap; });
    }

    function stop({ rejoin = true, tune = false, keepCopy = false } = {}) {
      asked += 1;
      if (!run) return;
      if (!keepCopy) clearLink();
      if (run.excerpt && run.excerpt === invitation) {
        parts.invite.hidden = false;
        if (rejoin && deck.contains?.(document.activeElement)) parts.listen.focus({ preventScroll: true });
      }
      run = null;
      audio.pause();
      audio.removeAttribute("src");
      audio.load();
      lines.replaceChildren();
      setMediaKeys(null);
      show();
      onEnd(rejoin, tune);
    }

    // The live player leaves these keys alone while a replay runs.
    function setMediaKeys(item) {
      const keys = window.navigator?.mediaSession;
      if (!keys?.setActionHandler) return;
      const act = { play: toggle, pause: toggle, previoustrack: () => move(-1), nexttrack: () => move(1) };
      for (const [name, press] of Object.entries(act)) {
        try { keys.setActionHandler(name, item ? press : null); } catch (_) { /* The browser has no such key. */ }
      }
      if (item && window.MediaMetadata) {
        keys.metadata = new window.MediaMetadata({ title: item.speaker || "", artist: words.replay, album: title.textContent });
      }
    }

    const element = (tag, className, text) => {
      const el = document.createElement(tag);
      el.className = className;
      el.textContent = text;
      return el;
    };

    function row(item, i) {
      const li = document.createElement("li");
      if (item.kind !== "voice") return songRow(li, item, words.clock(item.started_at));
      const button = element("button", "script-entry", "");
      const meta = element("span", "script-meta", "");
      button.type = "button";
      meta.append(element("span", "script-speaker", item.speaker || ""), element("time", "script-time", words.clock(item.started_at)));
      button.append(meta, element("span", "script-body", item.text));
      const mark = item.speaker && face(item.speaker);
      if (mark) button.append(mark);
      button.addEventListener("click", () => { asked += 1; misses = 0; start(i); });
      li.append(button);
      return li;
    }

    function play(programme, items, reply = false, excerpt = null) {
      const wasOn = Boolean(run);
      if (run?.excerpt && invitation && !excerpt) parts.invite.hidden = false;
      run = { programme, items, at: -1, rows: items.map(row), reply, excerpt };
      misses = 0;
      lines.replaceChildren(...run.rows);
      if (!wasOn) onStart();
      start(spoken(0, 1));
    }

    function clearLink() {
      if (!parts.link) return;
      parts.link.value = "";
      parts.link.hidden = true;
      parts.manual.hidden = true;
    }

    function excerptLink() {
      if (!run || run.reply || !publicId(run.programme.id) || !channel()) return "";
      for (let i = run.at - 2; i <= run.at; i++) {
        const group = three(run.items, i);
        if (!group) continue;
        const path = [run.programme.id, ...group.map(item => item.id)].join("/");
        // Do not copy other request parameters or the current page fragment.
        return `${window.location.origin}/${query()}#talk/${path}`;
      }
      return "";
    }

    async function copyLink() {
      clearLink();
      const url = excerptLink();
      if (!url) return;
      const mine = run;
      const current = () => run === mine && url === excerptLink();
      try {
        await window.navigator.clipboard.writeText(url);
        if (current()) status.textContent = words.copied;
      } catch (_) {
        if (!current()) return;
        parts.link.value = url;
        parts.manual.hidden = false;
        parts.link.hidden = false;
        parts.link.focus();
        parts.link.select();
        status.textContent = "";
      }
    }

    // An incoming link never tunes out the live channel. Wait for a listener
    // to press Play and read the current public list, even on a second try.
    function offer(fragment) {
      if (!parts.invite) return;
      clearLink();
      const ids = typeof fragment === "string" && fragment.startsWith("#talk/")
        ? fragment.slice(6).split("/") : [];
      invitation = channel() && ids.length === 4 && ids.every(publicId) && new Set(ids.slice(1)).size === 3
        ? { channel: channel(), programme: ids[0], lines: ids.slice(1) } : null;
      parts.result.textContent = "";
      parts.invite.hidden = !invitation;
    }

    async function listen() {
      const choice = invitation;
      if (!choice || choice.channel !== channel()) return;
      if (busy()) {
        parts.result.textContent = words.busy;
        return;
      }
      parts.result.textContent = "";
      const mine = ++asked;
      const current = () => choice === invitation && mine === asked && channel() === choice.channel;
      let page;
      try {
        page = await fetchJson(`/replays/${choice.programme}${query()}`);
      } catch (err) {
        if (current()) parts.result.textContent = err?.status === 404 ? words.missing : words.failed;
        return;
      }
      if (!current()) return;
      if (busy()) {
        parts.result.textContent = words.busy;
        return;
      }
      const items = page?.channel === choice.channel && Array.isArray(page.items) ? page.items : [];
      const group = three(items, items.findIndex(item => item?.id === choice.lines[0]));
      if (!group || !group.every((line, i) => line.id === choice.lines[i])) {
        parts.result.textContent = words.missing;
        return;
      }
      parts.invite.hidden = true;
      play({ id: choice.programme, title: words.excerpt, started_at: group[0].started_at }, group, false, choice);
      pause.focus({ preventScroll: true });
      deck.scrollIntoView({ block: "nearest" });
    }

    async function open(programme) {
      const mine = ++asked;
      let items;
      try {
        items = (await fetchJson(`/replays/${programme.id}${query()}`)).items;
      } catch (_) {
        if (mine === asked) say(words.failed);
        return;
      }
      if (mine !== asked) return;
      play(programme, items);
      pause.focus({ preventScroll: true });
      deck.scrollIntoView({ block: "start" });
    }

    // The inbox selects one public line. A withdrawn answer may have vanished
    // since the last status check, even when its programme is still available.
    async function reply({ programme_id, segment_id }, signal) {
      const mine = ++asked;
      const from = channel();
      const page = await fetchJson(`/replays/${programme_id}${query()}`, signal);
      if (signal.aborted || mine !== asked || channel() !== from) return;
      const answer = page.channel === from && page.items.find(item =>
        item.id === segment_id && item.kind === "voice" && item.audio_url === `/replays/voice/${segment_id}.mp3`);
      if (!answer) return false;
      play({ title: words.reply, started_at: answer.started_at }, [answer], true);
      pause.focus({ preventScroll: true });
      deck.scrollIntoView({ block: "start" });
      return true;
    }

    function say(text) {
      for (const place of [list, picks]) {
        const line = element("p", "muted", text);
        line.setAttribute("role", "status");
        place.querySelector("[role=status]")?.remove();
        place.append(line);
      }
    }

    async function load() {
      const from = channel();
      if (known && known.from === from && Date.now() - known.at < LIST_FRESH_MS) return known.programmes;
      const { programmes } = await fetchJson(`/replays${query()}`);
      if (from !== channel()) return null;
      known = { from, at: Date.now(), programmes };
      return programmes;
    }

    async function fill() {
      let programmes;
      try { programmes = await load(); } catch (_) { say(words.failed); return; }
      if (!programmes) return;
      const days = new Map();
      for (const programme of programmes) {
        const day = words.day(programme.started_at);
        days.set(day, [...(days.get(day) ?? []), programme]);
      }
      if (!days.size) {
        list.replaceChildren();
        say(words.none);
        return;
      }
      showDay(days, days.has(openDay) ? openDay : days.keys().next().value);
    }

    function showDay(days, day) {
      openDay = day;
      const tabs = element("div", "replay-days", "");
      const rows = element("ul", "rows replay-rows", "");
      tabs.setAttribute("role", "group");
      for (const name of days.keys()) {
        const tab = element("button", "chip", name);
        tab.type = "button";
        tab.setAttribute("aria-pressed", String(name === day));
        tab.addEventListener("click", () => showDay(days, name));
        tabs.append(tab);
      }
      for (const programme of days.get(day)) {
        const li = document.createElement("li");
        const button = element("button", "", "");
        const clock = words.clock(programme.started_at);
        button.type = "button";
        button.addEventListener("click", () => open(programme));
        fillRow(button, {
          title: element("span", "", programme.title), sub: `${clock} · ${words.length(programme.seconds)}`,
          kind: "programme", subject: { title: programme.title, start_hour: Number(clock.slice(0, 2)) },
        });
        li.append(button);
        rows.append(li);
      }
      list.replaceChildren(tabs, rows);
    }

    // The airings of the programme whose drawer is open.
    async function pick(show) {
      chosen = show;
      picks.hidden = true;
      if (!show) return;
      let programmes;
      try { programmes = await load(); } catch (_) { return; }
      if (chosen !== show || !programmes) return;
      const mine = programmes.filter((programme) => programme.title === show.title);
      if (!mine.length) return;
      picks.replaceChildren(element("strong", "", words.replay), ...mine.map((programme) => {
        const el = element("button", "chip", `${words.day(programme.started_at)} · ${words.length(programme.seconds)}`);
        el.type = "button";
        el.addEventListener("click", () => open(programme));
        return el;
      }));
      picks.hidden = false;
    }

    audio.addEventListener("ended", () => move(1, true));
    audio.addEventListener("playing", () => { misses = 0; show(); });
    audio.addEventListener("pause", show);
    audio.addEventListener("error", () => {
      if (!run) return;
      if (run.excerpt) {
        const choice = run.excerpt;
        stop();
        if (choice === invitation) {
          parts.result.textContent = words.failed;
          parts.listen.focus({ preventScroll: true });
        }
        return;
      }
      if (run.reply) {
        // The station checks a second time when it serves the recording.
        // Never substitute an adjacent line or leave a withdrawn script up.
        lines.replaceChildren();
        status.textContent = words.failed;
        pause.textContent = words.play;
        return;
      }
      misses += 1;
      if (misses < MISSES) return move(1, true);
      status.textContent = words.failed;
      show();
    });
    pause.addEventListener("click", toggle);
    back.addEventListener("click", () => move(-1));
    next.addEventListener("click", () => move(1));
    close.addEventListener("click", () => stop({ tune: run?.reply === true }));
    parts.share?.addEventListener("click", copyLink);
    parts.done?.addEventListener("click", () => {
      clearLink();
      if (run) pause.focus();
      else if (invitation) parts.listen.focus();
    });
    parts.listen?.addEventListener("click", listen);
    parts.dismiss?.addEventListener("click", () => { offer(""); dismiss(); });
    card.addEventListener("toggle", () => { if (card.open) fill(); });

    return {
      get active() { return run !== null; },
      stop, relevel, pick, reply, offer,
      // Another channel has its own past.
      forget() {
        offer("");
        stop();
        known = null;
        openDay = null;
        card.open = false;
        list.replaceChildren();
        pick(null);
      },
    };
  }

  window.RadioReplay = { create };
})();
