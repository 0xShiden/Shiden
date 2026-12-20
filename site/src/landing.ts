import { dots, element, logoSvg } from "./dom.ts";

// The hero art: a grid of dots that grow and brighten near a lightning bolt.
const WIDTH = 1360;
const HEIGHT = 900;
const GRID_STEP = 16;
const BOLT = [
  [1200, 40],
  [1050, 300],
  [1150, 322],
  [930, 600],
  [1020, 622],
  [850, 930],
];

/** Distance from a point to the nearest segment of the bolt. */
function distanceToBolt(x: number, y: number): number {
  let nearest = Infinity;
  for (let index = 0; index < BOLT.length - 1; index++) {
    const [startX, startY] = BOLT[index];
    const [endX, endY] = BOLT[index + 1];
    const spanX = endX - startX;
    const spanY = endY - startY;
    const along = ((x - startX) * spanX + (y - startY) * spanY) / (spanX * spanX + spanY * spanY);
    const clamped = Math.max(0, Math.min(1, along));
    nearest = Math.min(
      nearest,
      Math.hypot(x - startX - clamped * spanX, y - startY - clamped * spanY),
    );
  }
  return nearest;
}

// A fixed seed, so the art is the same on every visit instead of flickering between loads.
let seed = 11;
function random(): number {
  seed = (seed * 1_664_525 + 1_013_904_223) % 4_294_967_296;
  return seed / 4_294_967_296;
}

const circles: string[] = [];
for (let y = 0; y <= HEIGHT; y += GRID_STEP) {
  for (let x = 0; x <= WIDTH; x += GRID_STEP) {
    const distance = distanceToBolt(x, y);
    const core = Math.exp(-((distance / 40) ** 2)) * (0.55 + 0.55 * random());
    const halo = random() < 0.45 ? Math.exp(-((distance / 200) ** 2)) * 0.2 : 0;
    const intensity = core + halo;
    if (intensity < 0.06) {
      if (random() < 0.07) circles.push(`<circle cx="${x}" cy="${y}" r="1.2" fill="#2b2730"/>`);
      continue;
    }
    const fill = intensity > 0.8 ? "#eeeadc" : intensity > 0.5 ? "#b7a2ff" : "#6b2bff";
    const opacity = intensity > 0.5 ? 1 : Math.max(0.25, intensity * 1.8);
    const radius = 1 + 5.2 * Math.min(intensity, 1);
    circles.push(
      `<circle cx="${x}" cy="${y}" r="${radius.toFixed(1)}" fill="${fill}" ` +
        `opacity="${opacity.toFixed(2)}" style="animation-delay:${Math.round(y * 1.1)}ms"/>`,
    );
  }
}
element("field").innerHTML = circles.join("");

element("logo").insertAdjacentHTML("afterbegin", logoSvg(30));

// SPEC.md section 4. One dot is one percent, so 64.8% and 7.2% show as 65 and 7.
element("strategy-dots").innerHTML = dots([
  [90, "var(--cream)"],
  [10, "var(--lilac)"],
]);
element("fee-dots").innerHTML = dots([
  [65, "var(--cream)"],
  [7, "var(--lilac)"],
  [9, "var(--grey)"],
  [9, "var(--dark-grey)"],
  [5, "var(--violet)"],
  [5, "var(--deep-violet)"],
]);
