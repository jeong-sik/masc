/* Original 16:9 plates for the radio studio. The station supplies the clock.
   Seeking, joining late and drawing a preview never advance a hidden timeline. */
export const W = 960, H = 540;
export const { drawPlate, drawLogo, drawCaptions } = (() => {
  const TAU = Math.PI * 2;
  const PAPER = "#fff8e7";
  const ACCENT = "#ffda90";
  const RAIL_Y = 286;
  const INK = "#111329";
  const FONT = 'system-ui, "Apple SD Gothic Neo", "Noto Sans CJK KR", sans-serif';

  function rectangle(ctx, fill, x, y, width, height) {
    ctx.fillStyle = fill;
    ctx.fillRect(x, y, width, height);
  }

  function circle(ctx, fill, x, y, radius) {
    const disc = new Path2D();
    disc.arc(x, y, radius, 0, TAU);
    ctx.fillStyle = fill;
    ctx.fill(disc);
  }

  function shape(ctx, fill, path) {
    ctx.fillStyle = fill;
    ctx.fill(new Path2D(path));
  }

  function stroke(ctx, ink, width, path) {
    ctx.strokeStyle = ink;
    ctx.lineWidth = width;
    ctx.stroke(path);
  }

  function wash(ctx, top, bottom, ...stops) {
    const paint = ctx.createLinearGradient(0, top, 0, bottom);
    stops.forEach((color, i) => paint.addColorStop(i / (stops.length - 1), color));
    return paint;
  }

  function halo(ctx, color, x, y, radius) {
    const light = ctx.createRadialGradient(x, y, 0, x, y, radius);
    light.addColorStop(0, color);
    light.addColorStop(1, color.slice(0, 7) + "00");
    rectangle(ctx, light, x - radius, y - radius, 2 * radius, 2 * radius);
  }

  // Set the positions once per scene. The same windows stay lit across resizes.
  function scatter(seed) {
    return () => {
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      return seed / 0x100000000;
    };
  }

  const phase = value => value - Math.floor(value);

  // Rain. Three receding rows of rooftops and a transmission tower above the river.
  function nightCity(ctx) {
    const pick = scatter(8);
    const shore = 313;
    rectangle(ctx, wash(ctx, 0, shore, "#131938", "#434479", "#9385b6", "#ff9882"), 0, 0, W, H);
    halo(ctx, "#ffb7bf87", 638, 228, 320);
    halo(ctx, "#ffe6d363", 589, 101, 105);
    circle(ctx, "#ffe3ca", 589, 101, 32);
    shape(ctx, "#655691a8", "M468 90h104l29 5 62 4h-92zM530 112h102l57 5H583z");
    shape(ctx, "#b1a3d65c", "M0 110l296 22 90 8H78zM479 63l44 3 25 4H332l36-4zM734 89l60-8 166-6v23z");

    function towers(color, minHeight, rise, span, lights) {
      for (let x = -10; x < W; ) {
        const w = Math.floor((0.55 + pick()) * span);
        const roof = Math.floor(shore - minHeight - rise * pick());
        rectangle(ctx, color, x, roof, w, shore - roof);
        rectangle(ctx, color, x + w * .3, roof - 6, w * .4, 8);
        rectangle(ctx, "#15193355", x + w * .72, roof, w * .28, shore - roof);
        if (pick() < .45) rectangle(ctx, color, x + 6, roof - 21, 1, 22);
        for (let y = roof + 8; y < shore; y += 8) {
          for (let xx = x + 4; xx < x + w - 4; xx += 7) {
            if (pick() < lights) rectangle(ctx, pick() < .7 ? "#ffe3a7c7" : "#abccff87", xx, y, 4, 3);
          }
        }
        x += w + 2;
      }
    }
    towers("#70668c", 64, 50, 20, .09);
    towers("#403d69", 42, 120, 32, .26);
    shape(ctx, "#2c2c52", "M444 308L563 238 606 231 680 185 723 178 754 188 900 233 960 260V315Z");
    // Mast, glazed gallery and warm beacon.
    rectangle(ctx, "#282649", 718, 27, 4, 68);
    shape(ctx, "#242543", "M711 90H729L734 107 727 121 736 197H704L713 121 706 107Z");
    for (let y = 32; y < 90; y += 14) rectangle(ctx, "#ff988b", 718, y, 4, 7);
    rectangle(ctx, "#262545", 696, 92, 48, 17);
    rectangle(ctx, "#ffc29b", 694, 91, 52, 2);
    rectangle(ctx, "#ffa48b", 704, 112, 32, 2);
    for (let x = 699; x < 743; x += 5) rectangle(ctx, "#ffe2b0", x, 97, 3, 7);
    towers("#222345", 15, 88, 47, .34);
    rectangle(ctx, wash(ctx, shore, H, "#635b8d", "#363967", "#121937"), 0, shore, W, H - shore);
    // Reflections lengthen and separate towards the near bank.
    for (let i = 0; i < 54; i++) {
      const x = pick() * W, depth = (H - shore) * pick();
      const color = pick() > .4 ? "#ffb69944" : "#99aaff52";
      for (let j = 0; j < 50; j++) {
        const y = pick();
        rectangle(ctx, color, x + (pick() - .5) * (15 + y * 36), shore + y * depth, 1 + pick() * 12, 1.5);
      }
    }
    // Railway viaduct.
    for (let x = 31; x < W; x += 164) {
      ctx.save();
      ctx.translate(x, RAIL_Y + 8);
      shape(ctx, INK, "M-32 1H32L7 14V43H-7V14Z");
      rectangle(ctx, "#f2a98c", -26, 5, 52, 1);
      rectangle(ctx, "#17183099", -16, 41, 32, 4);
      ctx.restore();
    }
    rectangle(ctx, INK, 0, RAIL_Y, W, 12);
    rectangle(ctx, "#bba7c6", 0, RAIL_Y - 1, W, 1);
    for (let x = 12; x < W; x += 37) rectangle(ctx, "#ffb197", x, RAIL_Y + 3, 2, 2);
  }

  function passingTrain(ctx, time) {
    const car = 110, lamp = 32;
    const length = 4 * car;
    // Start the train off screen, including the glow around the headlight.
    const front = (W + length + lamp) * phase(.62 + time / 18) - lamp;
    ctx.save();
    ctx.translate(front, RAIL_Y);
    for (let x = -length; x < 0; x += car) {
      const body = x === -car ? car - 16 : car - 2;
      rectangle(ctx, "#886e86", x, -16, body, 15);
      rectangle(ctx, "#edaa99", x, -5, body, 2);
      rectangle(ctx, "#373450", x + 15, -18, 40, 2);
      for (let j = 0; j < 9; j++) {
        rectangle(ctx, j % 3 === 0 ? "#edad85" : "#ffe6a5", x + j * 11 + 6, -13, 8, 7);
      }
    }
    shape(ctx, "#c8979d", "M-16-16Q-7-16 0-2L-2 0H-16Z");
    halo(ctx, "#ffbe8070", 0, -5, lamp);
    circle(ctx, PAPER, 0, -5, 2.5);
    ctx.restore();
  }

  function rainLayer(seed, count, speed, length, ink) {
    const pick = scatter(seed);
    const drops = Array.from({ length: count }, () => ({
      x: pick(), y: pick(), speed: speed * (1 + pick() * .25),
    }));
    return { drops, length, ink };
  }

  const drizzleLayers = [
    rainLayer(13, 220, 175, 10, "#a7c8ff57"),
    rainLayer(18, 80, 310, 24, "#c2d5ff89"),
  ];

  function drizzle(ctx, time) {
    passingTrain(ctx, time);
    halo(ctx, "#ff776999", 720, 27, 8 + 6 * Math.cos(time * 3));
    circle(ctx, "#ff806e", 720, 27, 2);
    const reflections = new Path2D();
    for (let i = 0; i < 65; i++) {
      const x = (i * 139) % W + 8 * Math.sin(i + time);
      const y = 338 + (i * 43) % 186;
      reflections.moveTo(x, y);
      reflections.lineTo(x + 12 + 10 * Math.sin(3 * time + 7 * i), y);
    }
    stroke(ctx, "#ffdeb872", 1.3, reflections);
    // Enter the frame from above or the right, just outside the picture.
    for (const { drops: positions, length, ink } of drizzleLayers) {
      const drops = new Path2D();
      const slope = .24;
      for (const drop of positions) {
        const distance = time * drop.speed;
        const x = (W + 20) * phase(drop.x - distance * slope / (W + 20)) - 10;
        const y = (H + length) * phase(drop.y + distance / (H + length)) - length;
        drops.moveTo(x, y);
        drops.lineTo(x - length * slope, y + length);
      }
      stroke(ctx, ink, 1, drops);
    }
  }

  // Morning. Flat cuts of warm rock against the sun and cooler, nearer headlands.
  const SEA = 278, SUN_X = 656;

  function headlands(ctx) {
    rectangle(ctx, wash(ctx, 0, SEA, "#ae4352", "#f67c54", "#ffcc86"), 0, 0, W, H);
    halo(ctx, "#ffda7475", SUN_X, 179, 251);
    circle(ctx, wash(ctx, 72, SEA, "#fff2ba", "#ffde83"), SUN_X, 181, 111);
    shape(ctx, "#ffdfaa91", "M0 80h188l77 9H85zM467 103h124l53 4H524zM678 145l204-9h78v9zM241 150l276-9-54 9Z");
    shape(ctx, "#ce6150", "M0 125l86-11 42 21 83-36 177 66 65-4 90 43 57 13 104 60H0Z");
    shape(ctx, "#f68b5c", "M211 99l177 66 65-4 90 43-107-24-28 12-34-3 7-10-73-13 38 1Z");
    shape(ctx, "#a14646", "M0 172l54-18 47 2 101 29 113 4 121 28 93-4 84 42 42 24H0Z");
    shape(ctx, "#70394a", "M0 148l47 20 113 55 73-3 89 16 85 22 109 21H0Z");
    shape(ctx, "#ad4950", "M960 124l-84 46-31-4-30 18-45 11-19 21-56 34-17 29h282Z");
    shape(ctx, "#763446", "M960 163l-84 45-17 20-60 16-77 35h238Z");
    rectangle(ctx, wash(ctx, SEA, H, "#ffb575", "#e57057", "#824359", "#342842"), 0, SEA, W, H - SEA);
    const pick = scatter(29);
    for (let i = 0; i < 680; i++) {
      const depth = pick();
      const light = pick() < .4 ? "#ffce824f" : "#62304946";
      rectangle(ctx, light, pick() * W, SEA + depth * (H - SEA), 2 + depth * 85 * pick(), 1 + depth * 1.3);
    }
    shape(ctx, "#3c243d", "M0 205l62 19 56 27 104 21 98 8 58 25H0Z");
    shape(ctx, "#6d2c46", "M960 222l-63 6-66 33-18 19-45 13-33 17h225Z");
    shape(ctx, "#39253c", "M960 234l-40 11-38-4-57 14-14 20-31 6-12 15-32 9-18 17h242Z");
    shape(ctx, "#f07947", "M960 234l-40 11-38-4-57 14-14 20-31 6-12 15-32 9-18 17 29-14 23-1 17-23 40-12 8-15 47-13 39 4Z");
    // Whitewashed lighthouse.
    shape(ctx, PAPER, "M843 257L849 178H864L870 249Z");
    shape(ctx, "#9f4140", "M858 253V178H864L870 249Z");
    rectangle(ctx, INK, 843, 175, 27, 5);
    rectangle(ctx, INK, 849, 161, 15, 14);
    rectangle(ctx, "#ffecaf", 851, 163, 9, 10);
    shape(ctx, INK, "M844 161L856 152 869 161Z");
    rectangle(ctx, INK, 855, 146, 2, 9);
    for (let y = 190; y < 237; y += 20) rectangle(ctx, INK, 852, y, 3, 7);
  }

  function ebb(ctx, time) {
    // The light path widens towards the viewer.
    for (let i = 0; i < 74; i++) {
      const depth = i / 74;
      const y = SEA + (H - SEA) * depth + Math.sin(time * 1.8 + i);
      const spread = 34 + depth * 58;
      const x = SUN_X + spread * (.7 * Math.sin(i * 39) + .28 * Math.sin(i - time));
      const width = (1.2 + .75 * Math.sin(i * 11 + time * 2)) * (18 + depth * 21);
      rectangle(ctx, i % 3 ? "#ffdc8d96" : "#fff3b0d8", x - width / 2, y, width, 1 + depth * 2);
    }
    // Boat and wake follow a small swell. The sails turn with the hull.
    const x = 555 + 75 * Math.sin(time / 26);
    const y = 340 + Math.sin(time * 1.9) * 2;
    ctx.save();
    ctx.translate(x, y);
    for (let i = 0; i < 8; i++) {
      const drift = Math.sin(i + time * 2) * 5;
      rectangle(ctx, "#652d4466", -17 + drift + i, 3 + i * 4, 34 - 3 * i, 2);
    }
    rectangle(ctx, "#ffe6a4af", -48, 0, 88, 2);
    ctx.rotate(.036 * Math.sin(time * 1.5));
    shape(ctx, INK, "M-25-9H26L17-1H-17Z");
    shape(ctx, "#fff6cb", "M1-67V-13H22Q7-33 1-67");
    shape(ctx, "#762f44", "M-2-58V-13H-21Z");
    ctx.restore();
    const wings = new Path2D();
    for (const [dx, dy, size] of [[0, 0, 10], [30, -15, 6], [52, -6, 7]]) {
      const x = 467 + dx + 110 * Math.sin(time * .095);
      const y = 102 + dy + 12 * Math.cos(time * .39 + dx);
      const lift = size * .55 * Math.cos(time * 4 + dy);
      wings.moveTo(x - size, y - lift);
      wings.quadraticCurveTo(x - size / 3, y - 3, x, y);
      wings.quadraticCurveTo(x + size / 3, y - 3, x + size, y - lift);
    }
    stroke(ctx, "#56293c", 1.75, wings);
  }

  const SPINDLE_X = 638, SPINDLE_Y = 253;
  const RECORD_RPM = 100 / 3;

  function turntable(ctx) {
    rectangle(ctx, "#329d98", 0, 0, W, H);
    shape(ctx, "#11696c", "M0 0H567L27 540H0Z");
    shape(ctx, "#ff775d", "M-93 540L447 0H526L-14 540Z");
    shape(ctx, "#ffdb99", "M-8 540L532 0H548L8 540Z");
    const stripes = new Path2D();
    for (let x = 122; x < 315; x += 9) {
      stripes.moveTo(x, 0);
      stripes.lineTo(0, x);
    }
    stroke(ctx, "#39a999", 3, stripes);
    // The light on the grooves stays put as the label turns.
    ctx.save();
    ctx.translate(SPINDLE_X, SPINDLE_Y);
    circle(ctx, "#082f3761", -14, 17, 319);
    circle(ctx, "#141525", 0, 0, 319);
    circle(ctx, "#79c4ac", 0, 0, 311);
    circle(ctx, "#0b1321", 0, 0, 308);
    const grooves = new Path2D();
    for (let r = 117; r < 305; r += 3.3) {
      grooves.moveTo(r, 0);
      grooves.arc(0, 0, r, 0, TAU);
    }
    stroke(ctx, "#33445a", 1.35, grooves);
    for (const radius of [128, 161, 212, 257, 294]) {
      const ring = new Path2D();
      ring.arc(0, 0, radius, 0, TAU);
      stroke(ctx, "#081423", 4, ring);
    }
    for (const [angle, color] of [[-.57, "#51e3da"], [2.59, "#ff9d74"], [3.87, "#7fbcc3"]]) {
      for (let band = -18; band <= 18; band++) {
        const ray = new Path2D();
        const start = angle + band * .022;
        ray.arc(0, 0, 212, start, start + .023);
        ctx.globalAlpha = .53 * (1 - Math.abs(band) / 19) ** 2;
        stroke(ctx, color, 181, ray);
      }
    }
    ctx.restore();
    // Pivot and bent tonearm. The stylus rides outside the label.
    const arm = new Path2D("M906 74V242Q906 258 890 270L841 307");
    ctx.lineCap = "round";
    ctx.save();
    ctx.translate(-5, 11);
    stroke(ctx, "#05081785", 19, arm);
    shape(ctx, "#050817ad", "M815 315L849 288 866 308 832 336Z");
    ctx.restore();
    circle(ctx, "#133444", 906, 74, 38);
    circle(ctx, "#71989d", 906, 74, 30);
    circle(ctx, INK, 906, 74, 26);
    stroke(ctx, "#15243d", 16, arm);
    stroke(ctx, "#7b9aa3", 12, arm);
    stroke(ctx, "#ffede1", 6, arm);
    circle(ctx, "#fef4cd", 906, 74, 16);
    circle(ctx, "#18253a", 906, 74, 8);
    shape(ctx, "#f9debe", "M815 315L849 288 866 308 832 336Z");
    shape(ctx, "#fb6954", "M816 315L839 297 856 316 832 336Z");
    circle(ctx, INK, 846, 311, 3);
  }

  function rotateLabel(ctx, time) {
    ctx.save();
    ctx.translate(SPINDLE_X, SPINDLE_Y);
    ctx.rotate(TAU * phase(time * RECORD_RPM / 60));
    circle(ctx, "#ffe0a5", 0, 0, 100);
    circle(ctx, "#ff6f56", 0, 0, 94);
    circle(ctx, "#fff1bc", -31, -37, 33);
    shape(ctx, "#163647", "M-94 0Q-48-33 0 0T94 0A94 94 0 0 1-94 0Z");
    shape(ctx, "#64c3b2", "M-90 27Q-45-6 0 27T90 27Q45 79 0 49T-90 27Z");
    circle(ctx, PAPER, 0, 0, 12);
    circle(ctx, INK, 0, 0, 7);
    ctx.restore();
  }

  const MARGIN = 48;
  const graphemes = typeof Intl.Segmenter === "function" ? new Intl.Segmenter() : null;

  function fit(ctx, text, limit, end = "…") {
    const width = value => ctx.measureText(value).width;
    if (width(text) <= limit) return text;
    const chars = graphemes ? Array.from(graphemes.segment(text), part => part.segment) : Array.from(text);
    let left = 0, right = chars.length;
    while (left + 1 < right) {
      const middle = (left + right) >>> 1;
      if (width(chars.slice(0, middle).join("") + end) > limit) right = middle;
      else left = middle;
    }
    return chars.slice(0, left).join("").trimEnd() + end;
  }

  function write(ctx, text, x, baseline, font, width) {
    ctx.font = font + "px " + FONT;
    ctx.fillStyle = PAPER;
    const label = fit(ctx, text, width);
    ctx.fillText(label, x, baseline);
    return ctx.measureText(label).width;
  }

  function logo(ctx, info) {
    if (info.station || info.channel) {
      rectangle(ctx, wash(ctx, 0, 136, "#060718ad", "#06071800"), 0, 0, W, 136);
      const mast = MARGIN + 18;
      circle(ctx, ACCENT, mast, 55, 4);
      const signal = new Path2D();
      for (const side of [0, Math.PI]) {
        for (const radius of [11, 18]) {
          signal.moveTo(mast + radius * Math.cos(side - .79), 55 + radius * Math.sin(side - .79));
          signal.arc(mast, 55, radius, side - .79, side + .79);
        }
      }
      ctx.lineCap = "round";
      stroke(ctx, ACCENT, 3, signal);
      let x = mast + 34;
      if (info.station) x += write(ctx, info.station, x, 64, "750 26", 375);
      if (info.channel) {
        if (info.station) {
          rectangle(ctx, "#fff8e789", x + 18, 44, 2, 22);
          x += 38;
        }
        write(ctx, info.channel, x, 63, "550 23", W - MARGIN - x);
      }
    }
  }

  function captions(ctx, info) {
    if (!(info.tag || info.programme || info.title || info.byline)) return;
    rectangle(ctx, wash(ctx, 222, H, "#08071b00", "#09091dc4", "#060719ed"), 0, 222, W, H - 222);
    // Keep the water and the needle in the clear on the far right.
    const fade = ctx.createLinearGradient(595, 0, W, 0);
    fade.addColorStop(0, "#00000000");
    fade.addColorStop(1, "#000000bc");
    ctx.globalCompositeOperation = "destination-out";
    rectangle(ctx, fade, 0, 222, W, H - 222);
    ctx.globalCompositeOperation = "source-over";
    let baseline = 468;
    if (info.byline) {
      write(ctx, info.byline, MARGIN, baseline, "500 27", 728);
      baseline -= 45;
    }
    if (info.title) {
      const width = 720;
      ctx.font = "750 54px " + FONT;
      if (ctx.measureText(info.title).width <= width) {
        ctx.fillStyle = PAPER;
        ctx.fillText(info.title, MARGIN, baseline);
        baseline -= 68;
      } else {
        ctx.font = "750 46px " + FONT;
        let first = fit(ctx, info.title, width, "");
        const split = first.lastIndexOf(" ");
        if (first.length < info.title.length && split > first.length * .7) first = first.slice(0, split);
        const rest = info.title.slice(first.length).trimStart();
        if (rest) {
          write(ctx, rest, MARGIN, baseline, "750 46", width);
          baseline -= 55;
        }
        write(ctx, first, MARGIN, baseline, "750 46", width);
        baseline -= 59;
      }
    }
    let x = MARGIN;
    if (info.tag) {
      ctx.font = "750 20px " + FONT;
      const label = fit(ctx, info.tag, 210);
      const width = ctx.measureText(label).width + 26;
      rectangle(ctx, ACCENT, x, baseline - 25, width, 35);
      ctx.fillStyle = INK;
      ctx.fillText(label, x + 13, baseline);
      x += width + 17;
    }
    if (info.programme) write(ctx, info.programme, x, baseline, "650 23", 704 - x);
  }

  // Cache only the last still for this canvas. An offscreen surface for text
  // keeps its transparency mask from cutting holes in the artwork underneath.
  const frames = new WeakMap();

  function layer(surface, paint) {
    const image = surface.ownerDocument
      ? surface.ownerDocument.createElement("canvas")
      : new OffscreenCanvas(surface.width, surface.height);
    image.width = surface.width;
    image.height = surface.height;
    const pen = image.getContext("2d");
    pen.scale(image.width / W, image.height / H);
    paint(pen);
    return image;
  }

  function compose(surface, scene) {
    // An attached scene owns both layers. It has no reference to the
    // station or to the cached title layer drawn over it.
    if (typeof scene?.still === "function" && typeof scene.motion === "function") {
      return { scene, still: layer(surface, scene.still), motion: scene.motion };
    }
    switch (scene) {
      case "rain": return { scene, still: layer(surface, nightCity), motion: drizzle };
      case "tide": return { scene, still: layer(surface, headlands), motion: ebb };
      case "vinyl": return { scene, still: layer(surface, turntable), motion: rotateLabel };
      default: throw new RangeError("Unknown radio studio scene");
    }
  }

  function drawPlate(ctx, scene, seconds) {
    if (!Number.isFinite(seconds)) throw new RangeError("Invalid scene time");
    const { canvas } = ctx;
    let frame = frames.get(canvas);
    if (!frame || frame.scene !== scene || frame.still.width !== canvas.width || frame.still.height !== canvas.height) {
      frame = compose(canvas, scene);
      frames.set(canvas, frame);
    }

    ctx.drawImage(frame.still, 0, 0, W, H);
    frame.motion(ctx, seconds);
  }

  function overlay(paint, fields) {
    const cache = new WeakMap();
    return (ctx, info) => {
      const { canvas } = ctx;
      let entry = cache.get(canvas);
      if (!entry || entry.image.width !== canvas.width || entry.image.height !== canvas.height
          || fields.some(key => entry.labels[key] !== info[key])) {
        const labels = Object.fromEntries(fields.map(key => [key, info[key]]));
        entry = { image: layer(canvas, pen => paint(pen, labels)), labels };
        cache.set(canvas, entry);
      }
      ctx.drawImage(entry.image, 0, 0, W, H);
    };
  }

  const drawLogo = overlay(logo, ["station", "channel"]);
  const titles = overlay(captions, ["programme", "title", "byline", "tag"]);
  function drawCaptions(ctx, info) {
    titles(ctx, info);
    if (Number.isFinite(info.progress) && info.progress >= 0 && info.progress <= 1) {
      const length = W - 2 * MARGIN;
      rectangle(ctx, "#fff8e737", MARGIN, 499, length, 4);
      rectangle(ctx, ACCENT, MARGIN, 499, length * info.progress, 4);
    }
  }
  return { drawPlate, drawLogo, drawCaptions };
})();
