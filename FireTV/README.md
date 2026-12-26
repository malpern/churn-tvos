# Churn for Fire TV

A native Android TV app modelled on the Apple TV one, aimed at the oldest 4K stick: the 2018 Fire TV
Stick 4K (Fire OS 6, which is Android 7.1; 1.5 GB of memory).

**Now:** it finds Churn (by its tailnet name, or on port 4000 in the same home), signs in by a code
approved on a phone, and shows and plays the real library. What comes next is in `ECOSYSTEM.md`.

- `Connecting.kt` finds the server and signs in; `ServerChurn.kt` is everything it asks afterwards.
- `ChurnHttp.kt` is the only way out to the network. It gives the token to the signed-in server alone.
- A film the TV can't show as it is is asked for again, converted (`AppModel.simplify`).
- To look at it without a server, in a debug build:
  `adb shell am start -n com.malpern.churn.tv.debug/com.malpern.churn.tv.MainActivity --ez demo true`
- The check leaves a picture of each screen in `app/build/screens`. Look at them before a pull request.

## Build and test

Needs Android Studio (for its Java) and, from its SDK manager: Android 15 (API 35), build-tools
35.0.1, the command-line tools, and the system images `android-31;android-tv` and
`android-25;default` (arm64). Gradle fetches nothing else into the SDK.

- `Scripts/test.sh firetv` runs everything, on both versions of Android at once.
- `./gradlew assembleRelease` makes `app/build/outputs/apk/release/app-release.apk`. Judge speed
  only with this one, and only on a real stick: emulators are far faster, and debug builds slower.
- To put it on a stick: turn on Settings → My Fire TV → Developer options → ADB debugging, then
  `adb connect <its address>` and `adb install -r <the apk>`.

## Choices

- **The film has a surface of its own** (`PlayerView`), which an old stick needs for 4K and HDR.
- **Home isn't kept behind the film**, to save memory; its place in the rows is.
- **Skipping moves once**, when the presses stop, so an old stick doesn't load every place on the way.
- **The backdrop waits for focus to settle** (0.35 s) before loading. With Android's animations off,
  nothing grows or fades.
- Libraries are the newest that build against API 35.
