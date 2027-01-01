/* What a song needs before Apple Music can play it: its number in this
 * listener's storefront, and this tab's turn to use Apple's player. */
(function () {
  "use strict";

  const SONG_RE = /^[1-9][0-9]{0,19}$/;
  const COUNTRY_RE = /^[a-z]{2}$/i;
  const ANSWERS_MAX = 64;
  // Apple's player sounds in one tab of a browser. When another tab starts
  // it, or only opens this page, Apple pauses this tab's player without an
  // error. The tab that holds this lock plays, and the browser passes the
  // lock on when that tab closes.
  const TAB_LOCK = "masc.radio.apple_music";

  const isSong = id => typeof id === "string" && SONG_RE.test(id);
  const isLength = seconds => Number.isFinite(seconds) && seconds > 0;
  const alternatives = track => Array.isArray(track.alternatives) ? track.alternatives : [];

  function keep(map, key, value) {
    map.delete(key);
    map.set(key, value);
    while (map.size > ANSWERS_MAX) map.delete(map.keys().next().value);
  }

  // The station names a song's number for its own country. For a listener who
  // is signed in, it also looks up the number in that listener's storefront.
  function songs({ canPlay, storefrontId, channel }) {
    let country = "us";
    const answers = new Map();
    const asking = new Map();
    // By segment: the number found and, when Apple gave it, its length.
    const found = new Map();

    function storefront() {
      const id = storefrontId();
      return typeof id === "string" && COUNTRY_RE.test(id) ? id.toLowerCase() : country;
    }

    function setCountry(value) {
      if (typeof value === "string" && COUNTRY_RE.test(value)) country = value.toLowerCase();
    }

    function hasSong(seg) {
      return Boolean(seg?.track) && [seg.track, ...alternatives(seg.track)].some(item => isSong(item?.apple_song));
    }

    // The segment with the number found for it among its alternatives.
    function withSong(seg) {
      const song = seg?.track && found.get(seg.id);
      if (!song) return seg;
      const track = seg.track;
      const others = alternatives(track);
      if (track.apple_song === song.id || others.some(item => item?.apple_song === song.id)) return seg;
      const added = {
        id: `apple:${song.id}`,
        source: "apple_music",
        apple_song: song.id,
        artist: track.artist || "",
        title: track.title || "",
        seconds: song.seconds ?? (Number.isFinite(track.seconds) ? track.seconds : seg.duration),
      };
      return { ...seg, track: { ...track, alternatives: [...others, added] } };
    }

    async function ask(seg, key, query, refused) {
      try {
        const response = await fetch(`/on-air/apple-song?${query}`);
        const data = response.ok ? await response.json() : null;
        if (!data || data.active === false) return null;
        const id = isSong(data.apple_song) && data.apple_song !== refused ? data.apple_song : null;
        keep(answers, key, id);
        if (id) keep(found, seg.id, { id, seconds: isLength(data.seconds) ? data.seconds : null });
        return id;
      } catch (_) {
        return null;
      }
    }

    // `refused` is a number that Apple would not play for this listener.
    async function find(seg, refused = null) {
      if (!seg?.track || seg.kind !== "track" || !seg.id || !canPlay()) return null;
      const preferred = window.RadioListening?.preferred || "auto";
      // For a listener who chose Spotify or YouTube, Apple Music plays behind other windows.
      if (!["auto", "apple_music", "spotify", "youtube"].includes(preferred)) return null;
      const shop = storefront();
      const key = refused ? `${seg.id}:${shop}:alt:${refused}` : `${seg.id}:${shop}`;
      if (answers.has(key)) return answers.get(key);
      if (!asking.has(key)) {
        let query = `segment=${encodeURIComponent(seg.id)}&storefront=${encodeURIComponent(shop)}`;
        const ch = channel();
        if (ch) query += `&ch=${encodeURIComponent(ch)}`;
        if (isSong(refused)) query += `&exclude=${encodeURIComponent(refused)}`;
        asking.set(key, ask(seg, key, query, refused).finally(() => asking.delete(key)));
      }
      return asking.get(key);
    }

    const secondsOf = segmentId => found.get(segmentId)?.seconds ?? null;

    return { storefront, setCountry, hasSong, withSong, find, secondsOf };
  }

  // `passed` hears that the browser gave this tab the player that it waited
  // for, and `lost` that the listener started Apple Music in another tab.
  function tab({ passed, lost }) {
    const locks = window.navigator?.locks;
    let turn = null;
    let elsewhere = false;
    // The listener's own press in this tab may take the player from another.
    let claimed = false;

    function ask(options, answer) {
      const mine = turn = { held: false };
      locks.request(TAB_LOCK, options, lock => {
        if (mine !== turn) return undefined;
        mine.held = Boolean(lock);
        elsewhere = !lock;
        answer(mine.held);
        return lock && new Promise(resolve => { mine.release = resolve; });
      }).catch(() => {
        if (mine !== turn) return;
        if (!mine.held) {
          // A browser that refuses locks leaves this tab to play on its own.
          turn = null;
          elsewhere = false;
          answer(true);
          return;
        }
        claimed = false;
        elsewhere = true;
        wait();
        lost();
      });
    }

    function wait() {
      ask({}, passed);
    }

    // Whether this tab may start Apple's player, now or once the browser answers.
    function take() {
      const steal = claimed;
      claimed = false;
      if (!locks || turn?.held) return true;
      // Asking twice would find this tab's own first request in the way.
      if (!steal && turn?.answer) return turn.answer;
      if (!steal && elsewhere) return false;
      elsewhere = false;
      const replaced = turn?.settle;
      let settle;
      const answer = new Promise(resolve => { settle = resolve; });
      ask(steal ? { steal } : { ifAvailable: true }, held => {
        if (!held) wait();
        settle(held);
      });
      Object.assign(turn, { answer, settle });
      replaced?.(answer);
      return answer;
    }

    function release() {
      const left = turn;
      claimed = false;
      turn = null;
      elsewhere = false;
      left?.settle?.(false);
      left?.release?.();
    }

    return {
      take, release,
      claim() { claimed = true; },
      isClaimed: () => claimed,
      isHeld: () => Boolean(turn?.held),
      isElsewhere: () => elsewhere,
    };
  }

  window.RadioAppleMusic = { isSong, songs, tab };
})();
