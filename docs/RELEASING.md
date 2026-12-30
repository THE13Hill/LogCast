# Releasing

Release builds happen on GitHub Actions: `.github/workflows/release.yml` runs on
any `v*` tag and attaches the download set to that tag's release. Nothing is
built by hand, and nothing is uploaded by hand.

## Cut a release

```sh
git tag v1.0.0
git push origin v1.0.0
git push github v1.0.0
```

The tag must match the version the sources already carry — `MARKETING_VERSION`
in the two Xcode projects, `<Version>` in the two `.csproj` files and
`spec.version` in `LogCast.podspec`. Bump them first, commit, then tag.

To re-cut a release without touching the tag, run the workflow by hand
(**Actions → Release → Run workflow**) and pass the existing tag as `tag`.

## What the workflow builds

| Job | Runner | Output |
| --- | --- | --- |
| `framework` | `macos-15` | device and simulator archives of `LogCast`, combined into one XCFramework |
| `macos` | `macos-15` | `CastLogger.app` in a Release configuration, unsigned |
| `windows` | `windows-latest` | `publish.sh` for `win-x64`, `publish-legacy.sh` for the Windows 7 `win-x64` / `win-x86` builds |

All of them use the same scripts and Xcode settings as a local build, so a package
made in CI and one made on a Mac are equivalent.

## Assets

| Asset | Contents |
| --- | --- |
| `CastLogger-win-x64-<version>.zip` | .NET 8 self-contained single file |
| `CastLogger-win7-x64-<version>.zip` | .NET 6 legacy build, plus `Start-Legacy-With-Trace.cmd` |
| `CastLogger-win7-x86-<version>.zip` | .NET 6 legacy build, plus `Start-Legacy-With-Trace.cmd` |
| `CastLogger-macos-<version>.zip` | `CastLogger.app`, unsigned |
| `LogCast-<version>.xcframework.zip` | `ios-arm64` and `ios-arm64_x86_64-simulator` slices |
| `SHA256SUMS.txt` | SHA-256 of every `.zip` above |

The Windows packages are single self-contained executables — unpack one and run
`CastLogger.exe`; no runtime install is required. The macOS bundle carries no
Developer ID, so Gatekeeper holds the first launch: right-click the app and pick
**Open**, or run `xattr -dr com.apple.quarantine CastLogger.app`.

The release body carries the `binaryTarget` snippet for the framework, with the
checksum computed by `swift package compute-checksum`:

```swift
.binaryTarget(
    name: "LogCast",
    url: "https://github.com/THE13Hill/LogCast/releases/download/v1.0.0/LogCast-1.0.0.xcframework.zip",
    checksum: "<from the release notes>"
)
```

`SHA256SUMS.txt` uses the same digest in `sha256sum` form, so
`shasum -a 256 -c SHA256SUMS.txt` verifies a download.

## When CI is unavailable

The same artefacts can be produced locally and attached to the release by hand:

```sh
xcodebuild archive -project Caster/LogCast.xcodeproj -scheme LogCast \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath build/ios.xcarchive \
  SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO
xcodebuild archive -project Caster/LogCast.xcodeproj -scheme LogCast \
  -configuration Release -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -archivePath build/sim.xcarchive \
  SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO
xcodebuild -create-xcframework \
  -framework build/ios.xcarchive/Products/Library/Frameworks/LogCast.framework \
  -framework build/sim.xcarchive/Products/Library/Frameworks/LogCast.framework \
  -output build/LogCast.xcframework
ditto -c -k --sequesterRsrc --keepParent build/LogCast.xcframework \
  LogCast-1.0.0.xcframework.zip
swift package compute-checksum LogCast-1.0.0.xcframework.zip
```

The macOS receiver and the Windows packages follow the same pattern:

```sh
xcodebuild -project Receiver/macOS/CastLogger.xcodeproj -scheme CastLogger \
  -configuration Release -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
ditto -c -k --sequesterRsrc --keepParent \
  build/Build/Products/Release/CastLogger.app CastLogger-macos-1.0.0.zip
sh Receiver/Windows/tools/publish.sh win-x64            # artifacts/win-x64
sh Receiver/Windows/tools/publish-legacy.sh win-x64     # artifacts/win7-x64
```

The Windows packages need a .NET SDK on the machine that builds them;
`Receiver/Windows/README.md` covers the layout and `tools/publish.sh` only takes
a runtime identifier (`win-x64`; `win-x64`, `win-x86` for the legacy script).
