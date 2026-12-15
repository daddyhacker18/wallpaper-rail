# Wallpaper Rail on www.mullins1.com

What the website has to do for the app. The app's side is `Sources/WallpaperRail/Updates.swift`, `Support.swift`, `build.sh` and `tools/release.sh`.

Wallpaper Rail is free. Anyone who'd like to give something for it can, from a page on the website: the app's **Support Wallpaper Rail…** opens it. There are no licence keys and no trial. (Until 14 Dec 2026 the website version had a 14-day trial and was bought with a licence key through Paddle. No copy with that was ever offered for download, only to Giles as a beta.)

## Addresses the app depends on

These are built into copies of the app, so once one ships they can't move. Keep them working for good, or redirect them.

| Address | What it is |
|---|---|
| `https://www.mullins1.com/wallpaper-rail/appcast.xml` | The update feed for releases, checked daily. A static file uploaded with each release. |
| `https://www.mullins1.com/wallpaper-rail/appcast-beta.xml` | The update feed for betas and releases, for copies with **Get beta versions** turned on. |
| `https://www.mullins1.com/wallpaper-rail/support` | Opened by **Support Wallpaper Rail…**, in every version but the App Store's. Redirects to wherever tips are taken, so that can change without changing the app. |
| `https://www.mullins1.com/wallpaper-rail/buy` | Opened by 0.2.0's **Buy on the Website…**, a beta only Giles had. Redirect it to `/wallpaper-rail/support`. |

## Downloads and updates

There are two update feeds. `appcast.xml` offers releases. `appcast-beta.xml` offers betas and releases, and is read by copies with **Get beta versions** turned on in Settings › General.

Giles makes each release on his Mac:
1. He writes `release-notes/<version>.txt`, one short change a line, after setting the version in `Info.plist`, and commits.
2. `tools/release.sh beta` or `tools/release.sh release` builds the website version, zips it, and adds it to the feeds with Sparkle's `generate_appcast`, which signs it with the key in the login keychain. A beta goes in the beta feed only; a release goes in both. It prints the website's `npm run add-release` command, which puts the files on the site.
3. Until there is a Developer ID, the build is signed for his Mac only and isn't notarised: fine for him and testers, not for the public.

The app shows a new version found by its daily check as **Wallpaper Rail <version> Is Available…** at the top of the menu bar menu, without taking focus. Choosing it, or Check for Updates…, shows the list of changes with Install Update. The app then installs it and starts again on the new version.

A copy from before 0.2.0 has no beta setting. To give one the beta feed, quit it and run `defaults write ~/Library/Containers/uk.co.novomomentum.WallpaperRail/Data/Library/Preferences/uk.co.novomomentum.WallpaperRail SUFeedURL https://www.mullins1.com/wallpaper-rail/appcast-beta.xml`. Sparkle reads that in place of the built-in feed. From 0.2.0 on, the app reads it once as **Get beta versions** turned on, and removes it.

The website needs to:
- Serve `/wallpaper-rail/appcast.xml`, `/wallpaper-rail/appcast-beta.xml` and `/wallpaper-rail/updates/*` as static files over HTTPS. Cache the feeds for minutes at most, while the zips can be cached for good.
- Point `/wallpaper-rail/download` at the newest release's zip, never a beta's.
- Leave the feeds exactly as uploaded. Their signatures break if anything changes them.
