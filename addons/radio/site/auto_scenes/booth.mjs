// A suspended ribbon microphone and a tape deck seen through the studio glass.
// Everything is drawn in the same 960 × 540 space as the studio title layer.
const TAU = Math.PI * 2;
const deck = [[342, 225], [462, 225]];

function box(c, x, y, w, h, fill, radius = 0) {
  c.beginPath();
  c.roundRect(x, y, w, h, radius);
  c.fillStyle = fill;
  c.fill();
}

function dot(c, x, y, r, fill) {
  c.beginPath();
  c.arc(x, y, r, 0, TAU);
  c.fillStyle = fill;
  c.fill();
}

function line(c, path, ink, width) {
  c.strokeStyle = ink;
  c.lineWidth = width;
  c.stroke(new Path2D(path));
}

function metal(c, x, width, stops) {
  const g = c.createLinearGradient(x, 0, x + width, 0);
  stops.forEach((color, i) => g.addColorStop(i / (stops.length - 1), color));
  return g;
}

function glow(c, x, y, radius, hue) {
  const g = c.createRadialGradient(x, y, 0, x, y, radius);
  g.addColorStop(0, hue);
  g.addColorStop(1, hue.slice(0, 7) + "00");
  dot(c, x, y, radius, g);
}

function microphone(c) {
  const shadow = "#111728";
  const rim = "#faac72";
  const bronze = metal(c, -82, 164, ["#ad5361", "#ffc880", "#fd985a", "#873d45", "#301f33", "#995561"]);
  // Cord bends around the upper boom. Two separate rails hold the pivot.
  line(c, "M753 125C729 39 837 85 895 -16", shadow, 9);
  for (const offset of [0, 22]) {
    c.save();
    c.translate(0, offset);
    line(c, "M723 82L903 -18", shadow, 17);
    line(c, "M723 76L903 -24", "#785365", 3);
    c.restore();
  }
  c.save();
  c.translate(697, 229);
  c.rotate(.21);
  for (const [r, color] of [[26, shadow], [18, "#634058"], [8, "#ed9968"]]) dot(c, 0, -142, r, color);
  const yoke = "M-98 15V-73Q-98 -122 -55 -122H55Q98 -122 98 -73V15";
  line(c, yoke, shadow, 18);
  line(c, yoke, bronze, 10);
  box(c, -82, -101, 164, 221, shadow, 55);
  box(c, -79, -99, 158, 216, bronze, 54);
  box(c, -70, -91, 140, 200, "#2d2132", 48);
  c.save();
  c.clip();
  for (let x = -69; x < 70; x += 4) box(c, x, -91, 1, 200, "#71414b");
  for (let y = -88; y < 109; y += 15) {
    box(c, -71, y + 2, 142, 10, "#0d1325");
    box(c, -71, y, 142, 7, bronze);
    box(c, -60, y, 48, 1.2, "#ffe4ad");
  }
  c.restore();
  box(c, -12, -97, 24, 212, bronze, 10);
  box(c, -10, -91, 3, 198, "#fff0b38c", 2);
  for (const side of [-1, 1]) {
    box(c, side * 87 - 13, -8, 26, 24, shadow, 5);
    dot(c, side * 97, 4, 16, "#432338");
    dot(c, side * 97, 4, 12, bronze);
    dot(c, side * 97, 4, 6, shadow);
  }
  dot(c, 0, 30, 26, rim);
  dot(c, 0, 30, 22, "#191f31");
  for (let i = -2; i <= 2; i++) {
    const h = 23 - 7 * Math.abs(i);
    box(c, i * 6 - 1.5, 30 - h / 2, 3, h, "#ffb675", 1.5);
  }
  c.restore();
}

function still(c) {
  box(c, 0, 0, 960, 540, "#1a1d33");
  const glass = c.createLinearGradient(0, 0, 0, 340);
  glass.addColorStop(0, "#172541");
  glass.addColorStop(.56, "#166072");
  glass.addColorStop(1, "#e48266");
  box(c, 36, 0, 810, 327, glass);
  glow(c, 419, 119, 215, "#27d5bb65");
  for (let i = 0; i < 26; i++) {
    const h = 48 + i * 87 % 114;
    const x = 36 + i * 31;
    box(c, x, 327 - h, 32, h, i % 3 ? "#25374c" : "#26304b");
    for (let j = 0; j < h / 11 - 1; j++) {
      box(c, x + 4, 333 - h + j * 11, 8, 4, (j + i) % 4 ? "#74c0bc93" : "#ffb16f");
    }
  }
  for (const x of [0, 202, 543, 817]) {
    box(c, x, 0, 36, 355, "#151929");
    box(c, x + 31, 0, 3, 327, "#ffbb7e66");
  }
  for (let x = 851; x < 960; x += 17) {
    box(c, x, 0, 13, 378, "#663645");
    box(c, x, 0, 4, 357, "#ad5853");
  }
  box(c, 0, 322, 960, 46, "#352137");
  box(c, 0, 322, 960, 4, "#ffb588");
  // Backlit studio sign.
  c.save();
  c.lineJoin = "round";
  c.lineCap = "round";
  c.shadowColor = "#ff5544";
  c.shadowBlur = 18;
  const mark = "M353 130V87H381M354 107H375M397 130V87L414 111L431 87V130";
  line(c, mark, "#ff5b4a", 10);
  line(c, mark, "#ffedbe", 5);
  for (const x of [325, 456]) {
    const side = x < 350 ? -1 : 1;
    for (const d of [0, 12]) {
      const x0 = x + side * d;
      line(c, `M${x0} 94q${side * 11} 14 0 28`, "#ffb377", 4);
    }
  }
  c.restore();
  box(c, 273, 160, 255, 167, "#101729", 9);
  box(c, 278, 165, 245, 156, "#475365", 7);
  for (const [x, y] of deck) dot(c, x, y, 53, "#172035");
  for (let i = 0; i < 3; i++) box(c, 299 + i * 18, 294, 12, 6, "#fcab72", 2);
  for (let i = 0; i < 2; i++) box(c, 401 + i * 48, 283, 42, 23, "#ffbe76", 2);
  box(c, 0, 368, 960, 172, "#512a3d");
  for (let x = 7; x < 960; x += 37) {
    box(c, x, 383, 30, 132, "#211d34", 4);
    box(c, x + 10, 394, 9, 9, "#64dac4", 2);
    box(c, x + 13, 418, 4, 72, "#080e20");
    box(c, x + 4, 421 + x * 7 % 43, 22, 14, "#c38572", 2);
  }
  glow(c, 657, 184, 247, "#ff963955");
  microphone(c);
}

function motion(c, seconds) {
  for (const [x, y] of deck) {
    c.save();
    c.translate(x, y);
    c.rotate(seconds * .93);
    dot(c, 0, 0, 49, "#91bdbe");
    dot(c, 0, 0, 44, "#68848f");
    for (let i = 0; i < 3; i++) {
      c.rotate(TAU / 3);
      dot(c, 0, -26, 14, "#192537");
    }
    dot(c, 0, 0, 9, "#e7cca1");
    dot(c, 0, 0, 4, "#232039");
    c.restore();
  }
  const pulse = .5 + .5 * Math.sin(seconds * 1.32);
  glow(c, 394, 108, 99 + pulse * 20, "#ff673946");
  for (let i = 0; i < 22; i++) {
    const x = 50 + (i * 211 + seconds * 7) % 829;
    const y = 300 - (i * 61 + seconds * 9) % 280;
    dot(c, x, y, .9 + i % 3 * .5, "#ffdeb073");
  }
}

export const booth = Object.freeze({ still, motion });
