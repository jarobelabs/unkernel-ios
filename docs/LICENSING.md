# Licensing

Related: [Pre-public checklist](pre-public-checklist.md) · [App Store](APP_STORE.md)

The app's own code (everything in this repository that Jarobe Labs wrote:
`App/Sources`, `Tests`, `web/src`, `Scripts`) is **GPL-2.0-or-later**: see
[`LICENSE`](../LICENSE). Each such file carries
`SPDX-License-Identifier: GPL-2.0-or-later`. Generated or vendored output
(`App/Web/`, `App/Resources/Licenses/`) carries no header.

What the app bundles:

| Component | License | Source |
| --- | --- | --- |
| `unkernel.wasm` (Linux kernel + unkernel kernel code) | GPL-2.0 | <https://github.com/pithings/unkernel/tree/8c60aa603a3e57e385b2abc7217702faf9a6cf81> (release [`v0.3.0-261211-8c60aa6`](https://github.com/pithings/unkernel/releases/tag/v0.3.0-261211-8c60aa6)) |
| unkernel SDK (JavaScript, in `app.js`) | MIT | same commit |
| xterm.js, @xterm/addon-fit, @xterm/addon-serialize | MIT | <https://github.com/xtermjs/xterm.js> (versions in `web/package-lock.json`) |
| Debian 13 image `debian-13.7-f690ed220a14dcec` | per package | [`debian-13-packages.tsv`](../App/Resources/Licenses/debian-13-packages.tsv): license, source package and version, snapshot.debian.org / sources.debian.org links |
| Alpine 3.24 image `alpine-3.24.4-7709c4a26075de90` | per package | [`alpine-3.24-packages.tsv`](../App/Resources/Licenses/alpine-3.24-packages.tsv): license, aports origin and commit ([aports `v3.24.4`](https://gitlab.alpinelinux.org/alpine/aports/-/tree/v3.24.4)) |

Debian is a registered trademark of Software in the Public Interest, Inc.
[`NOTICE`](../NOTICE) summarises this. The written offer for the complete
corresponding source of every GPL and LGPL component (GPL-2.0 §3(b)) is
[`SOURCE-OFFER.md`](../SOURCE-OFFER.md). All of it is shown in the app under
Settings › Acknowledgements.

### App Store distribution

As the copyright holder of the code Jarobe Labs owns in this repository,
Jarobe Labs grants this additional permission, in the manner of
[iSH](https://github.com/ish-app/ish):

> As an additional permission under GPL-2.0-or-later, you may distribute this
> program, or works based on it, through the Apple App Store and other app
> stores whose terms of service impose usage rules or digital rights
> management on the copies they distribute, provided that the corresponding
> source code of the program is made available under the GNU General Public
> License (for example under the terms of `SOURCE-OFFER.md`). This permission
> applies only to code whose copyright Jarobe Labs holds.

This permission does not, and cannot, extend to the kernel (`unkernel.wasm`)
or to any other third-party GPL or LGPL component the app bundles, including
the packages in the Debian and Alpine images. Those are distributed under
their own licenses, and nothing in the app's terms of use or its EULA
restricts the rights the GPL or LGPL gives you for them.

Whether to publish a custom App Store Connect EULA (instead of Apple's
standard one) is Patrick's decision and is not part of this change. This
section is not legal advice.
