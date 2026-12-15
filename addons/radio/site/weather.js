// Match locations in this document. The receiver never gets coordinate pairs.
(function () {
  "use strict";
  const byId = id => document.getElementById(id);
  const panel = byId("weather");
  if (!panel) return;
  const select = byId("weather-city");
  const locate = byId("weather-locate");
  const key = "radio.weather.station.1";
  const status = byId("weather-status");
  let version = 0;
  let data = null;
  let revision = null;
  let chosen = "";
  let expires = 0;
  let selectedAtStart = null;
  const national = new WeakMap();
  try {
    const saved = localStorage.getItem(key);
    if (/^[0-9]{2,3}$/.test(saved)) chosen = saved;
  } catch (_) {}

  function reading() {
    return data?.readings.find(item => String(item.id) === chosen);
  }

  function display(message = "") {
    if (!data) return;
    const city = reading();
    const title = byId("weather-now");
    const line = byId("weather-observation");
    select.value = chosen;
    byId("weather-setting").textContent = city ? "지역 변경" : "내 지역 설정";
    title.textContent = city ? city.name + " " + city.celsius.toFixed(1) + "°C" : "전국 날씨";
    let detail = "";
    if (data.readings.length) {
      const kst = new Date(data.observed_at * 1000).toLocaleTimeString("ko-KR", {
        timeZone: "Asia/Seoul", hour: "numeric", minute: "2-digit",
      });
      detail = "기상청 " + kst + " 관측";
      if (city) {
        if (city.sky) detail += " · " + city.sky;
        if (Number.isFinite(city.humidity)) detail += " · 습도 " + city.humidity + "%";
        if (city.audio) {
          detail += ". 다음 날씨 시간에 전국 소식에 이어 " + city.name + " 날씨를 들려드립니다.";
        } else {
          detail += ". 현재 음성은 전국 소식만 들을 수 있습니다.";
        }
      } else if (chosen) {
        detail += ". 선택한 관측소의 최신 자료가 없어 이번에는 전국 소식만 들려드립니다.";
      } else {
        detail += ". 전국 소식에 이어 들을 지역을 선택하세요.";
      }
    } else {
      detail = "새 관측 자료를 기다리고 있습니다. 방송은 그대로 이어집니다.";
    }
    line.textContent = detail;
    status.textContent = message;
    status.hidden = !message;
  }

  function choose(id, message, remember = true) {
    version += 1;
    locate.disabled = !data?.readings.length;
    chosen = id;
    if (remember) {
      try {
        if (id) localStorage.setItem(key, id);
        else localStorage.removeItem(key);
      } catch (_) {}
    }
    display(message);
  }

  window.addEventListener("storage", event => {
    if (event.key !== key && event.key !== null) return;
    if (event.storageArea && event.storageArea !== localStorage) return;
    choose(/^[0-9]{2,3}$/.test(event.newValue) ? event.newValue : "", "", false);
  });

  function distance(lat, lon, city) {
    const rad = Math.PI / 180;
    const d = Math.sin((city.lat - lat) * rad / 2) ** 2
      + Math.cos(lat * rad) * Math.cos(city.lat * rad) * Math.sin((city.lon - lon) * rad / 2) ** 2;
    return 12742 * Math.asin(Math.sqrt(Math.min(d, 1)));
  }

  select.addEventListener("change", () => choose(select.value, ""));
  locate.addEventListener("click", () => {
    if (!data?.readings.length || locate.disabled) return;
    const request = ++version;
    const unavailable = () => {
      if (request !== version) return;
      locate.disabled = false;
      display("위치를 확인하지 못했습니다. 관측 지점을 직접 선택해 주세요.");
    };
    if (!navigator.geolocation) return unavailable();
    locate.disabled = true;
    display("가까운 관측소를 찾는 중입니다.");
    try {
      navigator.geolocation.getCurrentPosition(({ coords }) => {
        if (request !== version || !data) return;
        let nearest = null;
        let km = Infinity;
        for (const city of data.readings) {
          if (!Number.isFinite(city.lat) || !Number.isFinite(city.lon)) continue;
          const d = distance(coords.latitude, coords.longitude, city);
          if (d < km) { km = d; nearest = city; }
        }
        locate.disabled = false;
        // Do not call a distant Korean station the listener's local weather.
        if (!nearest || km > 60) {
          display("가까운 관측소가 없습니다. 전국 방송을 듣거나 지역을 직접 선택하세요.");
          return;
        }
        choose(String(nearest.id), "가까운 지점으로 " + nearest.name + " 관측소를 선택했습니다.");
      }, unavailable, { enableHighAccuracy: false, timeout: 12000, maximumAge: 300000 });
    } catch (_) { unavailable(); }
  });

  function configure(report) {
    const next = report && JSON.stringify(report);
    if (report && data && next === revision) return;
    // A regional recording can finish while the permission prompt is open.
    // The coordinates and station list still belong to the same observation.
    if (data && report?.observed_at && data.observed_at === report.observed_at &&
        report.expires_at === data.expires_at && report.expires_at * 1000 > Date.now() &&
        data.readings.length === report.readings.length &&
        data.readings.every((r, i) => r.id === report.readings[i].id)) {
      revision = next;
      data = report;
      display(status.textContent);
      return;
    }
    revision = next;
    clearTimeout(expires);
    version += 1;
    locate.disabled = false;
    data = report;
    panel.hidden = !data;
    if (!data) { selectedAtStart = null; return; }
    const cities = data.readings.slice().sort((a, b) => a.name.localeCompare(b.name, "ko"));
    select.replaceChildren(new Option("전국만 듣기", ""));
    for (const city of cities) select.add(new Option(city.name, String(city.id)));
    if (chosen && !reading()) select.add(new Option("선택한 지점 · 관측 대기", chosen));
    locate.disabled = !cities.length;
    if (data.expires_at) {
      const delay = data.expires_at * 1000 - Date.now();
      if (delay <= 0) return configure({ readings: [] });
      expires = setTimeout(() => configure({ readings: [] }), delay);
    }
    display();
  }

  function tune(snapshot) {
    const item = snapshot.playing;
    if (!item?.weather || item.kind !== "spot" || snapshot.mode !== "live" || snapshot.continuity) {
      selectedAtStart = null;
      return;
    }
    // Changing a preference does not restart the sentence already in progress.
    if (!selectedAtStart || selectedAtStart.id !== item.id || selectedAtStart.channel !== item.channel) {
      const code = item.weather.endings?.[chosen] ? chosen : "";
      selectedAtStart = { id: item.id, channel: item.channel, code };
    }
    if (national.has(item)) return;
    const city = item.weather.endings?.[selectedAtStart.code];
    if (!city || !/^\/voice\/weather-[0-9a-f]{64}\.mp3$/.test(city.audio_url)
        || !/^\/voice\/weather-[0-9a-f]{64}\.mp3$/.test(item.audio_url)
        || !(item.weather.observed_at <= snapshot.now && snapshot.now < item.weather.expires_at)) return;
    const turn = selectedAtStart;
    const original = { url: item.audio_url, text: item.text };
    turn.latest = item;
    national.set(item, {
      url: original.url,
      restore() {
        if (turn !== selectedAtStart) return false;
        turn.code = "";
        const caption = byId("np-text");
        if (caption?.textContent === item.text) caption.textContent = original.text;
        for (const seg of [item, turn.latest]) {
          seg.audio_url = original.url;
          seg.text = original.text;
          national.delete(seg);
        }
        return true;
      },
    });
    item.audio_url = city.audio_url;
    item.text = item.weather.intro + " " + city.text;
  }

  window.RadioWeather = { configure, tune, nationalFor: item => national.get(item) };
})();
