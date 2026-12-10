// SPDX-License-Identifier: GPL-2.0-or-later
// The one transformation applied to pasted text before it reaches the guest.
// Every paste (keyboard bar, edit menu, toolbar menu, ⌘V / a WebKit paste
// event) goes through window.UK.paste -> sanitizePaste -> term.paste, which
// adds bracketed-paste markers when the guest asked for them.

const BRACKETED_PASTE_MARKERS = /\x1b\[20[01]~/g;

/**
 * Prepares clipboard text for term.paste():
 * - removes the bracketed-paste markers ESC[200~ / ESC[201~, so pasted text
 *   cannot end the guest's bracketed paste early;
 * - turns CRLF into CR (xterm turns the remaining LF into CR itself).
 * Every other character, including `#`, `%`, `&`, `?` and non-ASCII text, is
 * passed through unchanged: no trimming, no URL encoding, no added newline.
 */
export function sanitizePaste(text: string): string {
  let out = text;
  // Repeat: removing one marker can join the pieces of another ("\x1b[20\x1b[201~1~").
  for (let prev = ""; prev !== out; ) {
    prev = out;
    out = out.replace(BRACKETED_PASTE_MARKERS, "");
  }
  return out.replace(/\r\n/g, "\r");
}
