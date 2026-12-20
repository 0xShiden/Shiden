// Small drawing helpers with no chain code, so the landing page loads none.

const LOGO_ROWS = [
  [2, 3, 4],
  [1, 2, 3],
  [0, 1, 2],
  [0, 1, 2, 3, 4],
  [2, 3, 4],
  [1, 2, 3],
  [0, 1, 2],
];

/** Finds an element the page's own HTML defines. A missing id is a bug, so it throws. */
export function element<T extends HTMLElement = HTMLElement>(id: string): T {
  const found = document.getElementById(id);
  if (!found) throw new Error(`Missing element #${id}`);
  return found as T;
}

/** The S-bolt mark as SVG: an S drawn as lightning, with one violet dot where it turns. */
export function logoSvg(heightPixels: number): string {
  const dots = LOGO_ROWS.flatMap((columns, row) =>
    columns.map((column) => {
      const fill = row === 3 && column === 4 ? "var(--lilac)" : "currentColor";
      return `<circle cx="${column + 0.5}" cy="${row + 0.5}" r=".4" fill="${fill}"/>`;
    }),
  ).join("");
  return `<svg aria-hidden="true" viewBox="0 0 5 7" height="${heightPixels}">${dots}</svg>`;
}

/** A row of dots, the site's bar chart. `shares` are [count, CSS colour] pairs. */
export function dots(shares: [number, string][]): string {
  return shares
    .map(([count, colour]) => `<i style="background:${colour}"></i>`.repeat(count))
    .join("");
}
