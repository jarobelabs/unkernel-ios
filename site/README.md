# unkernel.jarobe.dev

Static site for the Unkernel iOS app: landing page, `/privacy` and `/support`.
No build step. Hand-written HTML and one stylesheet.

| | |
| --- | --- |
| Hosting | Vercel, project `unkernel-site` in the `jarobe` team (root directory `site`, no framework) |
| Domain | `unkernel.jarobe.dev`: A record `76.76.21.21` in Cloudflare DNS (DNS only), added to the Vercel project |
| Deploys | Merges to `main` that touch `site/` deploy to production through the Vercel Git connection. Pull requests get preview deployments |
| Routes | `cleanUrls` is on, so `privacy.html` is served at `/privacy` and `support.html` at `/support` |

The App Store Connect Privacy Policy URL, the Support URL and the in-app links
(`App/Sources/Core/AppLinks.swift`) point here. All three pages must return
HTTP 200 without login. When data collection changes, update `privacy.html`
together with `App/PrivacyInfo.xcprivacy`, `docs/TELEMETRY.md` and the App
Privacy answers in App Store Connect.

Preview locally: `cd site && python3 -m http.server 8000` (use `/privacy.html`
there, since clean URLs are a Vercel feature).
