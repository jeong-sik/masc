/* The mother-of-pearl cabinet: one compartment a programme, drawn from the
   station's own schedule. It reads names, titles and hours, and never touches playback. */
(function () {
  "use strict";

  const TAU = Math.PI * 2;
  const INK = "#120d15";
  const MILK = "#fffaf2";
  const GOLD = "#ffd98a";
  const LACQUER = "#0b0a0d";
  // Twelve drawers run round the door like the hours on a clock, the day's first at the upper left.
  const SPOTS = ["1 / 1", "1 / 2", "1 / 3", "1 / 4", "2 / 4", "3 / 4", "4 / 4", "4 / 3", "4 / 2", "4 / 1", "3 / 1", "2 / 1"];
  // A face or a pattern follows from its words alone. With this start value the
  // station's seven regular names get seven ear shapes and hues at least 30 degrees apart.
  const FACE_SEED = 575;
  const LIGHT_STEPS = 24;

  // The same words always give the same rolls.
  function dice(words) {
    let n = 2166136261 ^ FACE_SEED;
    for (const ch of words) n = Math.imul(n ^ ch.codePointAt(0), 16777619);
    return (sides) => {
      n = Math.imul(n ^ (n >>> 15), 2246822507);
      n = Math.imul(n ^ (n >>> 13), 3266489909);
      n ^= n >>> 16;
      return (n >>> 0) % sides;
    };
  }

  function traits(name) {
    const roll = dice(name);
    return { ear: roll(7), eye: roll(4), nose: roll(4), mark: roll(4), hue: roll(24) * 15, coat: roll(12) * 30, wide: roll(3) };
  }

  // Which programme each drawer holds. A programme keeps its drawer whatever is on
  // air and whatever is opened. A thirteenth one starts a row of its own.
  function arrange(shows) {
    const order = shows.map((_, i) => i).sort((a, b) => shows[a].start_hour - shows[b].start_hour);
    return Array.from({ length: Math.max(SPOTS.length, order.length) },
      (_, k) => ({ area: SPOTS[k] ?? "auto", show: order[k] ?? null }));
  }

  // The people of a programme. On the programme on air, a listed guest is here
  // once they have spoken, and anyone who spoke without being listed joins them.
  function cast(show, onAir, spoken) {
    const listed = [show.credit, ...(show.panelist_credits || [])].filter(Boolean);
    const names = onAir ? [...new Set([...listed, ...spoken])] : [...new Set(listed)];
    return names.map((name, i) => ({ name, host: i === 0 && name === show.credit, here: !onAir || spoken.has(name) }));
  }

  const round = (x, y, a, b = a) => ({
    d: `M${x - a} ${y}a${a} ${b} 0 1 0 ${2 * a} 0a${a} ${b} 0 1 0 ${-2 * a} 0Z`, box: [x - a, y - b, x + a, y + b],
  });
  const square = (x, y, w, h) => ({ d: `M${x} ${y}h${w}v${h}h${-w}Z`, box: [x, y, x + w, y + h] });
  const shape = (d, ...box) => ({ d, box });
  const outline = (piece) => (piece.path ??= new Path2D(piece.d));

  // A face in a 120 by 150 box. Each entry is one of
  // { hue, drift, pieces } for shell, { fill, pieces } or { line, width, d }.
  function face(name, host) {
    const t = traits(name);
    const masked = t.mark === 0;
    const pair = (d, mirrored, x0, y0, x1, y1) => [shape(d, x0, y0, x1, y1), shape(mirrored, 120 - x1, y0, 120 - x0, y1)];
    const skin = (...pieces) => ({ hue: t.hue, drift: 14, pieces });
    const fill = (colour, ...pieces) => ({ fill: colour, pieces });
    const line = (colour, width, d) => ({ line: colour, width, d });
    const ears = [
      () => skin(...pair("M28 54L22 8L55 38Z", "M92 54L98 8L65 38Z", 22, 8, 55, 54)),
      () => skin(round(31, 38, 15), round(89, 38, 15)),
      () => skin(round(43, 27, 10, 26), round(77, 27, 10, 26)),
      () => skin(...pair("M32 44Q2 42 9 92Q28 90 38 62Z", "M88 44Q118 42 111 92Q92 90 82 62Z", 7, 42, 38, 92)),
      () => skin(...pair("M26 60L30 20L56 40Z", "M94 60L90 20L64 40Z", 26, 20, 56, 60)),
      () => line(GOLD, 6, "M46 40L34 8M39 22L23 17M74 40L86 8M81 22L97 17"),
      () => ({ hue: t.coat, drift: 20, pieces: [shape("M44 44Q46 4 78 8Q66 18 78 42Z", 44, 6, 78, 44)] }),
    ][t.ear]();
    const mark = [
      () => [fill(INK, round(44, 66, 13, 11), round(76, 66, 13, 11))],
      () => [{ hue: t.coat, drift: 14, pieces: [shape("M52 37h16l-5 24h-6z", 52, 37, 68, 61)] }],
      () => [fill("#ff8f7a", round(33, 81, 6), round(87, 81, 6))],
      () => [],
    ][t.mark]();
    const eyes = [
      () => [fill(masked ? MILK : INK, round(45, 66, 4.5), round(75, 66, 4.5))],
      () => [fill(MILK, round(44, 65, 11), round(76, 65, 11)), fill(INK, round(46, 66, 5.5), round(74, 66, 5.5))],
      () => [line(masked ? MILK : INK, 4, "M37 65q8 7 16 0M67 65q8 7 16 0")],
      () => [fill(MILK, round(45, 66, 7), round(75, 66, 7)), fill(INK, round(45, 67, 3.5), round(75, 67, 3.5))],
    ][t.eye]();
    const nose = [
      () => [fill(MILK, round(60, 86, 15, 11)), fill(INK, round(60, 81, 5, 3.5))],
      () => [fill(GOLD, shape("M49 77h22l-11 18z", 49, 77, 71, 95))],
      () => [line(INK, 4, "M43 85q17 12 34 0")],
      () => [fill(INK, shape("M54 79h12l-6 7z", 54, 79, 66, 86)), line(MILK, 2.5, "M20 79l20 3M20 91l20-2M100 79l-20 3M100 91l-20-2")],
    ][t.nose]();
    const headphones = host
      ? [line(INK, 8, "M22 68a38 38 0 0 1 76 0"), { hue: 350, drift: 12, pieces: [square(14, 58, 14, 27), square(92, 58, 14, 27)] }]
      : [];
    return [
      { hue: t.coat, drift: 20, pieces: [shape("M16 150q-4-44 44-46q48 2 44 46z", 14, 104, 106, 150)] },
      ears, skin(round(60, 68, 36, 30 + t.wide * 2)), ...mark, ...eyes, ...nose, ...headphones,
      { hue: (t.hue + 180) % 360, drift: 24, pieces: [shape("M60 113l-15-8v16zM60 113l15-8v16z", 45, 105, 75, 121)] },
    ];
  }

  // A programme's pattern: the title sets the petals, the hour a sun or a moon.
  function emblem(show) {
    const roll = dice(show.title || "");
    const petals = 5 + roll(7);
    const kind = roll(4);
    const hue = roll(24) * 15;
    const second = (hue + 120 + roll(5) * 30) % 360;
    const hour = Number.isInteger(show.start_hour) ? show.start_hour : 12;
    return {
      petals, day: hour >= 6 && hour < 18,
      rings: [{ kind, reach: 1, hue, turn: 0 }, { kind: (kind + 1 + roll(3)) % 4, reach: 0.62, hue: second, turn: 0.5 }],
    };
  }

  const petal = (kind, len, half) => [
    () => shape(`M0 0C${-half * 1.5} ${-len * 0.35} ${-half} ${-len} 0 ${-len}C${half} ${-len} ${half * 1.5} ${-len * 0.35} 0 0Z`, -half * 1.2, -len, half * 1.2, 0),
    () => shape(`M0 0Q${-half * 2} ${-len * 0.5} 0 ${-len}Q${half * 2} ${-len * 0.5} 0 0Z`, -half, -len, half, 0),
    () => shape(`M0 0L${-half} ${-len * 0.62}L0 ${-len}L${half} ${-len * 0.62}Z`, -half, -len, half, 0),
    () => shape(`M0 0C${-half * 1.9} ${-len * 0.6} ${-half} ${-len * 1.1} 0 ${-len * 0.84}C${half} ${-len * 1.1} ${half * 1.9} ${-len * 0.6} 0 0Z`, -half * 1.3, -len, half * 1.3, 0),
  ][kind]();

  const noise = (a, b) => { const v = Math.sin(a * 127.1 + b * 311.7) * 43758.5453; return v - Math.floor(v); };

  function painter(ctx, light) {
    function shell(x, y, hue, drift, r, s, dim) {
      const a = x * 0.013 + y * 0.019 + light.x * 5 + r * 1.8;
      const gleam = Math.pow(0.5 + 0.5 * Math.sin(a * 2.3 + light.y * 4 + s * 6), 3);
      return `hsl(${hue + drift * Math.sin(a)} ${(48 + 28 * r) * (dim ? 0.6 : 1)}% ${(50 + 18 * s + 26 * gleam) * (dim ? 0.6 : 1)}%)`;
    }

    // Fills one piece with cut shell: small triangles, dark seams, pale growth lines.
    function inlay(piece, hue, drift, dim, size) {
      const path = outline(piece);
      const [x0, y0, x1, y1] = piece.box;
      const cell = size ?? Math.max(9, Math.min(24, Math.min(x1 - x0, y1 - y0) / 2.8));
      const seed = x0 * 0.37 + y0;
      ctx.lineJoin = "round";
      ctx.strokeStyle = LACQUER;
      ctx.lineWidth = 4;
      ctx.stroke(path);
      ctx.save();
      ctx.clip(path);
      const at = (i, j) => [
        x0 + (i + (noise(i + seed, j) - 0.5) * 0.8) * cell,
        y0 + (j + (noise(j, i + 9 + seed) - 0.5) * 0.8) * cell,
      ];
      ctx.lineWidth = Math.max(0.7, cell * 0.07);
      for (let j = -1; j * cell < y1 - y0 + cell; j += 1) {
        for (let i = -1; i * cell < x1 - x0 + cell; i += 1) {
          const p = at(i, j), q = at(i + 1, j), r = at(i, j + 1), t = at(i + 1, j + 1);
          [[p, q, r], [q, t, r]].forEach((corners, n) => {
            ctx.beginPath();
            ctx.moveTo(...corners[0]);
            ctx.lineTo(...corners[1]);
            ctx.lineTo(...corners[2]);
            ctx.closePath();
            ctx.fillStyle = shell(corners[0][0] + seed, corners[0][1], hue, drift, noise(i + n * 31 + seed, j), noise(j + 5, i + n * 17 + seed), dim);
            ctx.fill();
            ctx.stroke();
          });
        }
      }
      ctx.strokeStyle = dim ? "rgba(255,255,255,.07)" : "rgba(255,255,255,.24)";
      ctx.lineWidth = 1.6;
      for (let y = y0 - 8; y < y1 + 8; y += 8) {
        ctx.beginPath();
        for (let x = x0; x <= x1 + 18; x += 18) ctx.lineTo(x, y + 5 * Math.sin(x * 0.045 + y * 0.08 + light.x * 6 + seed));
        ctx.stroke();
      }
      ctx.restore();
      ctx.strokeStyle = dim ? "rgba(255,240,250,.26)" : "rgba(255,250,240,.75)";
      ctx.lineWidth = 1;
      ctx.stroke(path);
    }

    function part(entry, dim) {
      if (entry.line) {
        ctx.lineCap = "round";
        ctx.strokeStyle = entry.line;
        ctx.lineWidth = entry.width;
        ctx.stroke(new Path2D(entry.d));
        return;
      }
      if (entry.fill) {
        ctx.save();
        if (dim && entry.fill !== INK) ctx.globalAlpha *= 0.45;
        ctx.fillStyle = entry.fill;
        for (const piece of entry.pieces) ctx.fill(outline(piece));
        ctx.restore();
        return;
      }
      for (const piece of entry.pieces) inlay(piece, entry.hue, entry.drift, dim);
    }

    function flower(show, x, y, r, dim) {
      const { petals, day, rings } = emblem(show);
      ctx.save();
      ctx.translate(x, y);
      for (const ring of rings) {
        const len = r * ring.reach;
        const piece = petal(ring.kind, len, len * Math.sin(Math.PI / petals) * 0.82);
        for (let k = 0; k < petals; k += 1) {
          const a = (k + ring.turn) / petals * TAU;
          ctx.save();
          ctx.rotate(a);
          inlay(piece, ring.hue + 34 * Math.sin(a + light.x * 4), 26, dim, Math.max(4, r / 6));
          ctx.restore();
        }
      }
      const m = r * 0.24;
      ctx.fillStyle = LACQUER;
      ctx.fill(new Path2D(round(0, 0, m * 1.25).d));
      ctx.fillStyle = dim ? "#c9a25c" : "#ffe2a3";
      ctx.fill(new Path2D(day ? round(0, 0, m).d
        : `M${m * 0.3} ${-m}a${m} ${m} 0 1 0 ${m * 0.7} ${m * 1.35}a${m * 0.85} ${m * 0.85} 0 0 1 ${-m * 0.7} ${-m * 1.35}Z`));
      ctx.restore();
    }

    function crane(x, y, s, mirrored) {
      ctx.save();
      ctx.translate(x, y);
      ctx.scale(mirrored ? -s : s, s);
      ctx.lineCap = "round";
      ctx.strokeStyle = "#efe6d8";
      ctx.lineWidth = 3;
      ctx.stroke(new Path2D("M168 84L212 98M22 75L4 82"));
      ctx.lineWidth = 7;
      ctx.stroke(new Path2D("M64 71Q40 56 24 74"));
      inlay(shape("M92 66Q84 30 46 0Q66 4 80 14Q92 8 102 22Q114 22 118 36Q128 42 128 66Z", 46, 0, 128, 66), 200, 55, false, 11);
      inlay(shape("M102 78Q110 112 88 146Q110 138 122 122Q134 122 138 106Q150 102 148 78Z", 88, 78, 150, 146), 330, 45, false, 11);
      inlay(shape("M58 70Q90 50 130 62Q152 70 172 84Q130 94 96 88Q72 84 58 70Z", 58, 50, 172, 94), 48, 30, false, 11);
      ctx.fillStyle = "#ff5a43";
      ctx.fill(new Path2D(round(26, 69, 5.5).d));
      ctx.restore();
    }

    return { shell, inlay, part, flower, crane };
  }

  // A record for a song: a shell rim, black grooves and a label coloured by the title.
  function record(words, { inlay }, ctx) {
    const hue = dice(words)(24) * 15;
    inlay(round(60, 60, 55), hue, 40, false, 20);
    ctx.fillStyle = INK;
    ctx.fill(new Path2D(round(60, 60, 47).d));
    ctx.strokeStyle = "rgba(255,250,240,.2)";
    ctx.lineWidth = 1.5;
    for (const r of [41, 35, 29]) ctx.stroke(new Path2D(round(60, 60, r).d));
    inlay(round(60, 60, 22), (hue + 150) % 360, 30, false, 11);
    ctx.fillStyle = INK;
    ctx.fill(new Path2D(round(60, 60, 4).d));
  }

  // The small picture at the head of a list row, on its own lacquer tile. A list is
  // rebuilt often, so each picture is drawn once and copied after that.
  const STAMP_PIXELS = 112;
  const STAMPS_KEPT = 300;
  const STILL = { x: 0.3, y: 0.3 };
  const stamps = new Map();

  function stamp(kind, subject) {
    const key = `${kind}|${kind === "programme" ? `${subject.title}|${subject.start_hour}` : subject}`;
    if (!stamps.has(key)) {
      if (stamps.size >= STAMPS_KEPT) stamps.clear();
      const tile = document.createElement("canvas");
      tile.width = tile.height = STAMP_PIXELS;
      const ctx = tile.getContext("2d");
      const brush = painter(ctx, STILL);
      ctx.scale(STAMP_PIXELS / 120, STAMP_PIXELS / 120);
      ctx.fillStyle = "#1a131c";
      ctx.fillRect(0, 0, 120, 120);
      if (kind === "face") for (const entry of face(subject, false)) brush.part(entry, false);
      else if (kind === "programme") brush.flower(subject, 60, 60, 50, false);
      else record(subject, brush, ctx);
      stamps.set(key, tile);
    }
    const el = document.createElement("canvas");
    el.width = el.height = STAMP_PIXELS;
    el.className = "mark";
    el.setAttribute("aria-hidden", "true");
    el.getContext("2d").drawImage(stamps.get(key), 0, 0);
    return el;
  }

  function fit(canvas) {
    const w = canvas.clientWidth;
    const h = canvas.clientHeight;
    const d = Math.min(2, window.devicePixelRatio || 1);
    if (canvas.width !== Math.round(w * d) || canvas.height !== Math.round(h * d)) {
      canvas.width = Math.round(w * d);
      canvas.height = Math.round(h * d);
    }
    const ctx = canvas.getContext("2d");
    ctx.setTransform(d, 0, 0, d, 0, 0);
    ctx.clearRect(0, 0, w, h);
    return { ctx, w, h, d };
  }

  function create({ hero, scene, tide, box, note, words, opened }) {
    const light = { x: 0.3, y: 0.3 };
    const kept = new Map();
    const still = window.matchMedia?.("(prefers-reduced-motion: reduce)");
    let shows = [], now = -1, open = 0, spoken = new Set(), live = false, frame = 0, wave = null, passed = 0, drawn = "";

    let speaker;
    const door = document.createElement("button");
    door.type = "button";
    door.className = "cab-door";
    const badge = document.createElement("span");
    badge.className = "cab-badge";
    const people = document.createElement("ul");
    people.className = "cab-people";
    people.hidden = true;
    box.after(people);
    door.append(badge);
    door.addEventListener("click", () => choose(now >= 0 ? now : 0));
    box.append(door);
    const drawers = [];

    function drawerAt(k, area) {
      if (drawers[k]) return drawers[k];
      const el = document.createElement("button");
      const tag = document.createElement("span");
      const name = document.createElement("span");
      el.type = "button";
      el.className = "cab-drawer";
      el.style.gridArea = area;
      tag.className = "cab-tag";
      name.className = "cab-name";
      el.append(tag, name);
      box.append(el);
      drawers[k] = el;
      return el;
    }

    function choose(index) {
      open = index;
      label();
      redraw();
      opened?.(shows[open]);
    }

    const hours = (show) => words.hours(show);

    function label() {
      const show = shows[open];
      box.hidden = !show;
      note.hidden = !show || open === now;
      if (!show) {
        people.hidden = true;
        people.replaceChildren();
        return;
      }
      const onAir = open === now;
      badge.textContent = hours(show);
      badge.hidden = !badge.textContent;
      const who = cast(show, onAir, spoken);
      // The picture shows up to five portraits. Keep every credit visible
      // and the accessible name of the door independent of its size.
      door.setAttribute("aria-label", [show.title, hours(show), onAir && live ? words.onAir : "",
        ...who.map(({ name, here }) => here ? name : `${name} (${words.away})`)].filter(Boolean).join(", "));
      people.hidden = !who.length;
      people.setAttribute("aria-label", show.title || "");
      people.replaceChildren(...who.map(({ name, host, here }) => {
        const item = document.createElement("li");
        const role = document.createElement("span");
        const credit = document.createElement("bdi");
        const talking = onAir && live && name === speaker;
        item.classList.toggle("is-away", !here);
        if (talking) item.setAttribute("aria-current", "true");
        role.textContent = [host ? words.host : words.guest,
          talking ? words.speaking : !here ? words.waiting : ""].filter(Boolean).join(" · ");
        credit.textContent = name;
        item.append(role, credit);
        return item;
      }));
      note.replaceChildren();
      if (open !== now) {
        const title = document.createElement("strong");
        title.textContent = show.title || "";
        note.append(title);
        for (const text of [[hours(show), show.concept].filter(Boolean).join(" · "), show.topic]) {
          if (!text) continue;
          const row = document.createElement("span");
          row.textContent = text;
          note.append(row);
        }
      }
      // Only the drawer of the programme on air says so, and it never moves.
      const places = arrange(shows);
      for (const extra of drawers.splice(places.length)) extra.remove();
      places.forEach(({ area, show: index }, k) => {
        const el = drawerAt(k, area);
        const item = shows[index];
        const [tag, name] = el.children;
        const onAirNow = Boolean(item) && index === now && live;
        el.disabled = !item;
        el.classList.toggle("is-live", onAirNow);
        el.classList.toggle("is-open", Boolean(item) && index === open);
        tag.textContent = !item ? "" : onAirNow ? words.onAir : words.at(item);
        name.textContent = item?.title ?? "";
        el.setAttribute("aria-label", item
          ? [item.title, hours(item), onAirNow ? words.onAir : ""].filter(Boolean).join(", ") : words.empty);
        el.setAttribute("aria-pressed", String(Boolean(item) && index === open));
        el.onclick = item ? () => choose(index) : null;
      });
    }

    // A closed drawer hardly changes with the light, so it is drawn once per size.
    function drawer(show, b, d) {
      const w = Math.round(b.w * d);
      const h = Math.round(b.h * d);
      const key = `${show.title}|${show.start_hour}|${w}x${h}`;
      if (kept.has(key)) return kept.get(key);
      if (kept.size > shows.length * 4) kept.clear();
      const el = document.createElement("canvas");
      el.width = w;
      el.height = h;
      const ctx = el.getContext("2d");
      ctx.scale(d, d);
      ctx.fillStyle = "#1a131c";
      ctx.fillRect(0, 0, b.w, b.h);
      painter(ctx, light).flower(show, ...bloom(b), true);
      kept.set(key, el);
      return el;
    }

    // The flower sits above the drawer's words.
    const bloom = (b) => [b.w / 2, b.h * 0.34, Math.min(b.w * 0.4, b.h * 0.31)];

    function drawScene() {
      if (!scene.clientWidth) return;
      const { ctx, w, h, d } = fit(scene);
      if (!shows[open] || !box.clientWidth) return;
      const { inlay, part, flower, crane, shell } = painter(ctx, light);
      const at = scene.getBoundingClientRect();
      const rect = (el) => { const b = el.getBoundingClientRect(); return { x: b.left - at.left, y: b.top - at.top, w: b.width, h: b.height }; };
      const g = rect(box);
      const u = Math.max(0.42, Math.min(1, g.w / 720));
      const top = g.y - 16 * u, right = g.x + g.w, low = g.y + g.h, mid = g.x + g.w / 2;

      inlay(round(right - 34 * u, top - 104 * u, 48 * u), 45, 40, false, 15 * u);
      const peak = (x, y, half, hue, dim) => {
        const piece = shape(`M${x - half} ${h}C${x - half * 0.75} ${y + 150} ${x - half * 0.42} ${y + 6} ${x} ${y}C${x + half * 0.42} ${y + 6} ${x + half * 0.75} ${y + 150} ${x + half} ${h}Z`, x - half, y, x + half, h);
        ctx.fillStyle = LACQUER;
        ctx.fill(outline(piece));
        inlay(piece, hue, 62, dim, 30);
      };
      peak(right + 90 * u, g.y + g.h * 0.36, 130, 300, false);
      peak(g.x - 14 * u, g.y + g.h * 0.6, 58 * u, 170, false);
      crane(g.x + 24 * u, top - 196 * u, 0.8 * u, false);
      crane(right - 104 * u, top - 176 * u, 0.5 * u, true);

      const roof = 66 * u, l = Math.max(3, g.x - 44 * u), r = Math.min(w - 3, right + 44 * u), rw = r - l, tip = top - roof - 84 * u;
      ctx.lineCap = "round";
      ctx.strokeStyle = GOLD;
      ctx.lineWidth = 4 * u;
      ctx.stroke(new Path2D(`M${mid - 20 * u} ${top - roof}L${mid} ${tip}L${mid + 20 * u} ${top - roof}M${mid - 14 * u} ${top - roof - 25 * u}H${mid + 14 * u}M${mid - 8 * u} ${top - roof - 50 * u}H${mid + 8 * u}`));
      if (live) {
        [18, 32, 46].forEach((reach, i) => {
          ctx.strokeStyle = shell(mid + i * 50, tip, 180 + i * 60, 40, 0.8, 0.9);
          ctx.lineWidth = 5 * u;
          for (const side of [0, Math.PI]) {
            ctx.beginPath();
            ctx.arc(mid, tip, reach * u, side - 0.7, side + 0.7);
            ctx.stroke();
          }
        });
      }
      ctx.fillStyle = live ? "#ff6a52" : "#6d5866";
      ctx.fill(new Path2D(round(mid, tip, 8 * u).d));
      const tiles = shape(`M${l} ${top - 20 * u}C${l + rw * 0.07} ${top - 14 * u} ${l + rw * 0.09} ${top - roof * 0.7} ${l + rw * 0.14} ${top - roof}H${r - rw * 0.14}C${r - rw * 0.09} ${top - roof * 0.7} ${r - rw * 0.07} ${top - 14 * u} ${r} ${top - 20 * u}L${r - 12 * u} ${top}H${l + 12 * u}Z`, l, top - roof, r, top);
      inlay(tiles, 182, 46, false, 19 * u);
      ctx.save();
      ctx.clip(outline(tiles));
      ctx.strokeStyle = "rgba(11,10,13,.8)";
      ctx.lineWidth = 3 * u;
      for (let x = l; x < r; x += 20 * u) {
        ctx.beginPath();
        ctx.moveTo(x - (x - mid) * 0.16, top - roof);
        ctx.lineTo(x, top);
        ctx.stroke();
      }
      ctx.restore();
      inlay(square(l + rw * 0.13, top - roof - 9 * u, rw * 0.74, 10 * u), 45, 24, false, 13);
      const m = 17 * u, t = 8 * u, tall = g.h + 16 * u + m;
      const wood = ctx.createLinearGradient(0, top, 0, low);
      wood.addColorStop(0, "#2a1a22");
      wood.addColorStop(1, "#0f0b11");
      ctx.fillStyle = wood;
      ctx.fillRect(g.x - m, top, g.w + 2 * m, tall);
      for (const strip of [square(g.x - m, top, g.w + 2 * m, t), square(g.x - m, low + m - t, g.w + 2 * m, t),
        square(g.x - m, top + t, t, tall - 2 * t), square(right + m - t, top + t, t, tall - 2 * t)]) inlay(strip, 200, 95, false, 13);

      const glow = (b) => {
        ctx.save();
        ctx.shadowColor = "#ffcf6b";
        ctx.shadowBlur = 44;
        ctx.fillStyle = "#ffcf6b";
        ctx.fillRect(b.x, b.y, b.w, b.h);
        ctx.restore();
      };
      const f = rect(door);
      const lit = open === now && live;
      const who = cast(shows[open], open === now, spoken).slice(0, 5);
      const size = [1.5, 1.4, 1.1, 0.84, 0.68][who.length - 1];
      if (lit) glow(f);
      ctx.save();
      ctx.translate(f.x, f.y);
      ctx.scale(f.w / 410, f.h / 305);
      ctx.clip(new Path2D(square(0, 0, 410, 305).d));
      ctx.fillStyle = "#261a29";
      ctx.fillRect(0, 0, 410, 305);
      if (lit) inlay(square(0, 0, 410, 305), 45, 12, false, 38);
      flower(shows[open], 205, 60, 52, false);
      inlay(square(0, 262, 410, 43), 30, 16, false);
      who.forEach(({ name, host, here }, k) => {
        ctx.save();
        ctx.translate(410 * (k + 0.5) / who.length - 60 * size, 270 - 150 * size);
        ctx.scale(size, size);
        for (const entry of face(name, host)) part(entry, !here);
        ctx.restore();
      });
      inlay(square(16, 250, 378, 20), 24, 14, false);
      ctx.restore();
      ctx.strokeStyle = lit ? GOLD : "#f6eef2";
      ctx.lineWidth = 3;
      ctx.strokeRect(f.x, f.y, f.w, f.h);

      arrange(shows).forEach(({ show: index }, k) => {
        const b = rect(drawers[k]);
        const item = shows[index];
        const burning = Boolean(item) && index === now && live;
        const opened = Boolean(item) && index === open;
        if (burning) {
          glow(b);
          ctx.save();
          ctx.translate(b.x, b.y);
          inlay(square(0, 0, b.w, b.h), 45, 12, false, 24 * u);
          flower(item, ...bloom(b), false);
          ctx.restore();
        } else if (item) {
          ctx.drawImage(drawer(item, b, d), b.x, b.y, b.w, b.h);
        } else {
          ctx.fillStyle = "#1a131c";
          ctx.fillRect(b.x, b.y, b.w, b.h);
        }
        ctx.strokeStyle = burning ? GOLD : opened ? "#f6eef2" : "#6d5866";
        ctx.lineWidth = opened ? 3 : 1.5;
        ctx.strokeRect(b.x, b.y, b.w, b.h);
        ctx.fillStyle = GOLD;
        ctx.beginPath();
        ctx.arc(b.x + b.w / 2, b.y + 6 * u, 2.4 * u, 0, TAU);
        ctx.fill();
      });
    }

    // The waves are the song's progress: shell up to the present, bare outline after it.
    function drawTide() {
      if (!tide.clientWidth) return;
      const { ctx, w, h } = fit(tide);
      const { shell } = painter(ctx, light);
      const done = passed * w;
      for (let row = 0; row * 22 < h + 22; row += 1) {
        for (let i = -1; i < w / 52 + 1; i += 1) {
          const x = i * 52 + (row % 2 ? 26 : 0), y = 34 + row * 22, reached = x < done;
          for (let n = 0; n < 4; n += 1) {
            ctx.beginPath();
            ctx.arc(x, y, 34 - n * 8.5, Math.PI, 0);
            ctx.closePath();
            ctx.fillStyle = n % 2 ? LACQUER : reached ? shell(x + n * 30, y, 175 + row * 14, 62, noise(i, row + n), noise(row, i + n)) : "#241d28";
            ctx.fill();
            ctx.strokeStyle = reached ? LACQUER : "#51435a";
            ctx.lineWidth = 1.5;
            ctx.stroke();
          }
        }
      }
    }

    // Nothing is drawn for a tab in the background; the page catches up when it returns.
    function redraw() {
      cancelAnimationFrame(frame);
      if (document.hidden) return;
      frame = requestAnimationFrame(() => { drawScene(); drawTide(); });
    }

    // The light follows a mouse in steps, so a small move does not redraw the page.
    // A finger on the same canvas is scrolling.
    hero.addEventListener("pointermove", (event) => {
      if (still?.matches || event.pointerType !== "mouse") return;
      const b = hero.getBoundingClientRect();
      const x = Math.round((event.clientX - b.left) / b.width * LIGHT_STEPS) / LIGHT_STEPS;
      const y = Math.round((event.clientY - b.top) / b.height * LIGHT_STEPS) / LIGHT_STEPS;
      if (x === light.x && y === light.y) return;
      light.x = x;
      light.y = y;
      redraw();
    }, { passive: true });
    document.addEventListener("visibilitychange", redraw);
    new ResizeObserver(redraw).observe(hero);

    return {
      // Follows the station: `shows` in the order it sent them, `now` on air or -1.
      // The page asks every few seconds, and most answers change nothing here.
      show(next) {
        const key = JSON.stringify([next.now, next.live, next.speaker, [...next.spoken], next.shows.map((s) => [
          s.title, s.start, s.start_hour, s.end_hour, s.credit, s.panelist_credits, s.concept, s.topic,
        ])]);
        if (key === drawn) return;
        drawn = key;
        const sameNow = shows[now] && next.shows[next.now]
          && shows[now].title === next.shows[next.now].title && shows[now].start === next.shows[next.now].start;
        const before = shows[open];
        shows = next.shows;
        live = next.live;
        spoken = next.spoken;
        speaker = next.speaker;
        // The door follows the station to a new programme, and stays put when none is named.
        const place = before && (sameNow || next.now < 0)
          ? shows.findIndex((s) => s.title === before.title && s.start_hour === before.start_hour)
          : -1;
        now = next.now;
        open = place >= 0 ? place : Math.max(0, now);
        if (place < 0) opened?.(null);
        label();
        redraw();
      },
      progress(fraction) {
        passed = Math.max(0, Math.min(1, fraction || 0));
        const step = tide.clientWidth ? Math.round(passed * tide.clientWidth / 26) : null;
        if (step === wave || document.hidden) return;
        wave = step;
        drawTide();
      },
    };
  }

  window.RadioNacre = { traits, emblem, arrange, cast, face, stamp, create };
})();
