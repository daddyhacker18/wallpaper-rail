# Wallpaper Rail

A Mac menu bar app that plays your wallpapers like music: a queue of images from your own folders, Photos albums and a few free online sources, across one screen or several, spanned or one each.

It is free. Download it from [its page](https://mullins1.com/software/wallpaper-rail/), which also says what it needs and what has changed. If you like it, you can [support Wallpaper Rail](https://www.mullins1.com/wallpaper-rail/support).

## Requirements

- A Mac with Apple silicon
- macOS 26 Tahoe

## Installing

1. Download the zip from [the app's page](https://mullins1.com/software/wallpaper-rail/), unzip it, and move **Wallpaper Rail** to Applications.
2. Open it. The first time, macOS refuses, as the app isn't signed by an identified developer.
3. Open **System Settings › Privacy & Security**, scroll to the note that Wallpaper Rail was blocked, click **Open Anyway** and enter your password. After that it opens as normal.

It keeps itself up to date. **Settings › General** can turn on beta versions.

## Good to know

- It can read your Pictures folder, macOS's own wallpapers, and any folder or image you add or drop in.
- To open it at login, turn that on in the welcome window or in Settings.
- Its settings and data are in `~/Library/Containers/uk.co.novomomentum.WallpaperRail`; anything it downloads or copies from Photos goes in `~/Pictures/Wallpapers`. Your own images are never moved or copied.
- To find its log, choose **Help › Show Log in Finder**.
- It keeps its own storage in check, at launch and once a day. **Settings › Storage** shows what it uses, and has a slider from **Save Space** to **Faster**: up to 500 MB, 1 GB (the default) or 5 GB of cache, with files it made kept longer the faster it is set, and at **Faster** the gallery kept loaded after its window closes. It also sets whether pictures from sources are sized to fit your screens (the default) or kept full size. Each source keeps its newest 25 to 500 pictures; a Photos album its newest 500 unless changed.
- To remove it: quit it, delete the app, remove it from Login Items in System Settings, and delete the two folders above.

### Upgrading from 0.1

The first time it runs, it moves your settings and data into its new folder.

- Folders outside Pictures show a lock. Select one and click **Allow Access…**.
- If Login Items lists Wallpaper Rail twice, remove both, then turn **Open Wallpaper Rail at login** back on in Settings.
- The old cache in `~/Library/Caches/com.giles.wallpapers` is deleted for you.

## Problems and ideas

1. Look through the [open issues](../../issues) first. If yours is already there, add to it rather than opening another: a thumbs-up on the first post, or a comment with anything new.
2. If it is not there, [open a new issue](../../issues/new/choose) and pick **A problem** or **An idea**.

For a problem, the app's log helps a great deal: choose **Help › Show Log in Finder**.

Everything written here is public. Leave out anything you would not want others to read, such as file paths with your name in them.

## Building

Needs Xcode 26. `./build.sh` makes `build/Wallpaper Rail.app`, sandboxed with `Resources/WallpaperRail.entitlements`. `./build.sh appstore` makes the App Store version. The icon is drawn by `tools/make-icon.swift`.

`./build.sh website` makes the version downloaded from the website, kept up to date by [Sparkle](https://sparkle-project.org). Sparkle is in this version only. `SIGN_IDENTITY="Developer ID Application: …" ./build.sh website` signs it for notarising. `tools/release.sh beta|release` makes a release of it and its update feeds; `docs/website.md` is how, and what the website needs. Only builds signed with the project's Sparkle key can update copies already out there.

Every version but the App Store's has **Support Wallpaper Rail…**, which opens `https://www.mullins1.com/wallpaper-rail/support`.

`./test.sh` runs the tests. The app's code is in `Sources/WallpaperRail`, a library the tests use; `Sources/Wallpapers` only starts it. The tests cover what can be checked without the screens: which images fit which screens, what the queue plays next, how screens are arranged, which update feed is read, which folders the sandbox allows, carrying over old settings, reading image folders, and reading each online source's feed.

## Licence

Copyright © 2026 Novo Momentum Limited.

Wallpaper Rail is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE).

The licence covers the code. It does not give permission to use the name Wallpaper Rail or its icon for another app: a changed version you share needs a name and icon of its own.
