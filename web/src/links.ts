// SPDX-License-Identifier: GPL-2.0-or-later
// URLs that a program broke across rows with real newlines (hard wraps).
//
// @xterm/addon-web-links already finds URLs inside one logical line, including
// rows the terminal itself wrapped (isWrapped). Some TUIs (Ink, Claude Code)
// break long text with real newlines, so a long URL there becomes several
// logical lines and the addon sees only pieces. This joins a row to the next
// when the row is full to its last column with URL characters and the next
// row starts with one, then reports only the URLs that cross such a join:
// everything else is the addon's, so one place never gets two different links.
//
// Pure: main.ts reads the buffer into Rows and registers the provider.

/** Characters a URL may contain (RFC 3986 unreserved, reserved and %). */
const URL_CHAR = /[A-Za-z0-9\-._~:/?#[\]@!$&'()*+,;=%]/;

/** Same pattern as @xterm/addon-web-links 0.12 (strictUrlRegex), so both agree on where a URL ends. */
const URL_RE = /https?:\/\/[^\s"'!*(){}|\\^<>`]*[^\s"':,.!?{}|\\^~[\]`()<>]/gi;

/**
 * At most this many rows are joined by hard wraps into one URL. Past it the
 * link would be a truncated URL, so this is generous: a 500-character sign-in
 * URL takes 13 rows on an iPhone in portrait (40 columns), more with big text.
 */
export const MAX_JOINED_ROWS = 64;

/** One terminal row: exactly one character per cell (anything that is not printable ASCII as a space). */
export type Row = { text: string; wrapped: boolean };

/** Cell position, 0-based row index into the given rows and 0-based column; end is inclusive. */
export type Cell = { row: number; col: number };
export type JoinedLink = { url: string; start: Cell; end: Cell };

/** Whether `next` continues a URL that fills `prev` to its last column. */
export function continuesHard(prev: string, next: string, cols: number): boolean {
  const last = prev.charAt(cols - 1);
  const first = next.charAt(0);
  return URL_CHAR.test(last) && URL_CHAR.test(first);
}

/** URLs in `rows` that run across at least one hard wrap, with their cell ranges. */
export function findHardWrappedLinks(rows: Row[], cols: number): JoinedLink[] {
  let text = "";
  const starts: number[] = [];
  const joins: number[] = [];
  let hardJoins = 0;
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i]!.text.padEnd(cols).slice(0, cols);
    if (i > 0 && !rows[i]!.wrapped) {
      if (hardJoins < MAX_JOINED_ROWS - 1 && continuesHard(rows[i - 1]!.text.padEnd(cols), row, cols)) {
        joins.push(text.length);
        hardJoins++;
      } else {
        text += "\n";
        hardJoins = 0;
      }
    }
    starts.push(text.length);
    text += row;
  }

  const cellAt = (offset: number): Cell => {
    let row = 0;
    while (row + 1 < starts.length && starts[row + 1]! <= offset) row++;
    return { row, col: offset - starts[row]! };
  };

  const links: JoinedLink[] = [];
  for (const m of text.matchAll(URL_RE)) {
    const s = m.index!;
    const e = s + m[0].length - 1;
    if (!joins.some((j) => j > s && j <= e)) continue;
    links.push({ url: m[0], start: cellAt(s), end: cellAt(e) });
  }
  return links;
}
