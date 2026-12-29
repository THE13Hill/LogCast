## Problem

<!-- What breaks, or what is missing, and for whom. -->

## Change

<!-- What you changed, and why this shape rather than another. -->

## Verification

<!-- Commands run, and for socket or delivery changes: device, OS, wired/Wi-Fi, receiver. -->

- [ ] `swift test`
- [ ] `xcodebuild -project Caster/LogCast.xcodeproj -scheme LogCast -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build`
- [ ] macOS receiver suite, when the change touches `Receiver/macOS`
- [ ] Windows core harness, when the change touches `Receiver/Windows`

## Compatibility

- [ ] Wire format unchanged (or: version bumped, both receivers updated, vectors updated in the same commit)
- [ ] Public headers unchanged (or: change is documented and justified)
