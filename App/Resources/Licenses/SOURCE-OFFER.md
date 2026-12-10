# Written offer for source code (GNU GPL v2, section 3(b))

Offer revision 1, 2026-12-10. Covers Unkernel for iPhone and iPad 1.0.0 and
every later build that bundles unkernel `v0.3.0-261208-e33fa0c` and the images
named below. The app shows its exact version and build under Settings ›
About; Settings › Acknowledgements shows this offer. A release that changes
any bundled component ships a new revision of this file.

## The offer

For at least three years after the last time we distribute a given version
of Unkernel, Jarobe Labs will give any third party a complete machine-readable
copy of the corresponding source code of every component of that version that
is licensed under the GNU General Public License (GPL) or the GNU Lesser
General Public License (LGPL). That covers:

- the kernel, `unkernel.wasm` (the Linux kernel and unkernel's own kernel
  code);
- every package installed in the bundled Debian 13 image
  (`debian-13.7-f690ed220a14dcec`) and Alpine Linux 3.24 image
  (`alpine-3.24.4-aec4c39d8fbadfdc`);
- the Unkernel app itself (GPL-2.0-or-later).

We deliver it on a medium customarily used for software interchange, for a
charge no more than our cost of physically performing the distribution.

To ask for it, email **shuff@jarobe.dev**. Include the app version and build
(Settings › About) and the components you want.

## Where the same source is published

These links are a convenience. They do not replace the offer above, which is
our obligation under GPL-2.0 section 3(b) and stays valid whether or not these
sites stay online.

- **Kernel** (`unkernel.wasm`, GPL-2.0): the unkernel repository at commit
  `e33fa0cd7c874eda0f3d586eb58832b14ccea7b1`,
  <https://github.com/pithings/unkernel/tree/e33fa0cd7c874eda0f3d586eb58832b14ccea7b1>,
  release tag `v0.3.0-261208-e33fa0c`,
  <https://github.com/pithings/unkernel/releases/tag/v0.3.0-261208-e33fa0c>.
- **Debian packages**: each package's source name and exact source version,
  with its links on <https://snapshot.debian.org> and
  <https://sources.debian.org>, are listed in
  [`App/Resources/Licenses/debian-13-packages.tsv`](App/Resources/Licenses/debian-13-packages.tsv)
  (in the app: Settings › Acknowledgements › Distributions › Packages).
- **Alpine packages**: the Alpine aports repository at tag `v3.24.4`,
  <https://gitlab.alpinelinux.org/alpine/aports/-/tree/v3.24.4>, and, for
  each package, the aports commit it was built from, listed in
  [`App/Resources/Licenses/alpine-3.24-packages.tsv`](App/Resources/Licenses/alpine-3.24-packages.tsv).
- **This app**: <https://github.com/jarobelabs/unkernel-ios>.
