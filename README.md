# xkcd reader for iPhone and iPad

An unofficial reader for Randall Munroe’s xkcd. Browse the archive, jump to a comic, zoom, and keep track of what you’ve read with bookmarks, favorites, and read/unread controls. Reading state can sync through iCloud.

## Build

Open `XKCDReader.xcodeproj`, select **Public**, and build for iOS 17 or later. To install on a physical device, choose your own signing team and bundle identifier. Regenerate the project with `xcodegen generate` after changing `project.yml`.

The app requests shared archive metadata over HTTPS. Image URLs and original comic links point to xkcd. When the metadata host is unavailable, the reader automatically checks the latest comic directly from xkcd with a per-install cooldown. Saved comics and reading state remain available.

## Credits

The original iOS reader was created by Michael Amaral. The code is available under the [MIT license](LICENSE.txt). Comics and accompanying text are by Randall Munroe under [xkcd’s license](https://xkcd.com/license.html). The bundled handwriting font comes from [xkcd-font](https://github.com/ipython/xkcd-font) and is distributed under [CC BY-NC 3.0](https://creativecommons.org/licenses/by-nc/3.0/).

## Optional notifications

To test push, register the chosen bundle identifier in a Firebase project and configure that app’s APNs credential in Firebase. Place its local Firebase configuration at `ModernXKCD/GoogleService-Info.plist` and regenerate the project. Build without that file to run the reader without push. An opted-in installation subscribes through Firebase Messaging. The default topic is `xkcd-new-comics`. For an isolated test build, override the Xcode setting `XKCD_NOTIFICATION_TOPIC` with `xkcd-test`.

The app does not collect reading state for the publisher. Firebase Messaging uses an installation registration to deliver optional alerts. See [Firebase’s Apple platform setup](https://firebase.google.com/docs/cloud-messaging/ios/get-started) for APNs configuration.
