# xkcd reader for iPhone and iPad

An unofficial reader for Randall Munroe’s xkcd. Browse the archive, jump to a comic, zoom, and keep track of what you’ve read with bookmarks, favorites, and read/unread controls. Reading state can sync through iCloud.

## Build

Open `XKCDReader.xcodeproj`, select **XKCDReader**, and build for iOS 17 or later. To install on a physical device, choose your own signing team and bundle identifier. Regenerate the project with `xcodegen generate` after changing `project.yml`.

The app can use a shared archive over HTTPS. To use your own host, create an untracked `ModernXKCD/ReaderConfiguration.plist` with the string key `archiveOrigin` set to your HTTPS origin, then run `xcodegen generate`. Serve the schema-version-1 manifest at `/v1/manifest.json` and the numbered pages it references. The format is defined in [HostedComicArchive.swift](ModernXKCD/HostedComicArchive.swift). Without this file, the app checks only the latest comic directly from xkcd. Image URLs and original comic links point to xkcd. When the metadata host is unavailable, the reader automatically checks the latest comic directly from xkcd with a per-install cooldown. Saved comics and reading state remain available. If the manifest advertises hashed `downloads` files, **Download all comic metadata** loads them from the menu. Optionally add an HTTPS `historicalArchiveOrigin` to the same local plist as a mirror of the historical download path. The app verifies the download against the manifest and falls back to the archive origin. Images load on demand and share a bounded device cache.

## Credits

The [original iOS reader](https://github.com/mamaral/xkcd-Open-Source) was created by Michael Amaral. The code is available under the [MIT license](LICENSE.txt). Comics and accompanying text are by Randall Munroe under [xkcd’s license](https://xkcd.com/license.html). The bundled handwriting font comes from [xkcd-font](https://github.com/ipython/xkcd-font) and is distributed under [CC BY-NC 3.0](https://creativecommons.org/licenses/by-nc/3.0/).

## Optional notifications

To test push, register the chosen bundle identifier in a Firebase project and configure that app’s APNs credential in Firebase. Place its local Firebase configuration at `ModernXKCD/GoogleService-Info.plist` and regenerate the project. Build without that file to run the reader without push. An opted-in installation subscribes through Firebase Messaging. The default topic is `xkcd-new-comics`. For an isolated test build, override the Xcode setting `XKCD_NOTIFICATION_TOPIC` with `xkcd-test`.

The app does not collect reading state for the publisher. Firebase Messaging uses an installation registration to deliver optional alerts. See [Firebase’s Apple platform setup](https://firebase.google.com/docs/cloud-messaging/ios/get-started) for APNs configuration.
