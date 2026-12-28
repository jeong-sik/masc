// A travelling ribbon follows the segment clock. It never samples a device,
// the receiver, or the volume of a recording.
const TAU = 2 * Math.PI;
const strands = 22;
const points = 128;

export function drawWave(ctx, seconds, width, height) {
  const mid = height * .39;
  const phase = TAU * (seconds % 24) / 24;
  const light = ctx.createLinearGradient(0, 0, width, 0);
  light.addColorStop(0, "#77edff00");
  light.addColorStop(.13, "#62dfef");
  light.addColorStop(.32, "#91ffe1");
  light.addColorStop(.54, "#ffe9b2");
  light.addColorStop(.74, "#ff9079");
  light.addColorStop(.89, "#ee84da");
  light.addColorStop(1, "#ee84da00");
  ctx.strokeStyle = light;
  ctx.lineJoin = "round";
  // Two travelling waves cross, with the fine threads between their edges
  // bunching at the nodes. Keep the ends on the same horizon.
  const profile = [];
  for (let p = 0; p <= points; p++) {
    const u = p / points;
    const x = u * width;
    const amplitude = Math.sin(Math.PI * u) * height;
    const a = Math.sin(2 * TAU * u - 3 * phase) * .116;
    const b = Math.cos(3 * TAU * u + 2 * phase) * .084;
    const bend = Math.sin(TAU * u + phase) * .055;
    profile.push({ x, top: mid + amplitude * a, drift: amplitude * (b - a), bend: amplitude * bend });
  }
  for (let i = 0; i <= strands; i++) {
    const mix = i / strands;
    const arch = Math.sin(mix * Math.PI);
    const line = new Path2D();
    line.moveTo(0, mid);
    for (const point of profile) {
      line.lineTo(point.x, point.top + mix * point.drift + arch * point.bend);
    }
    const edge = i === 0 || i === strands;
    if (edge) {
      ctx.globalAlpha = .08;
      ctx.lineWidth = 11;
      ctx.stroke(line);
    }
    ctx.lineWidth = edge ? 2 : 1;
    ctx.globalAlpha = edge ? .93 : .48 - .21 * arch;
    ctx.stroke(line);
  }
}
