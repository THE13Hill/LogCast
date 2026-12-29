# Host Integration Guide

This is the adoption path for an app that already has some form of in-app
diagnostic log surface (a debug screen, a settings switch, or a shared
configuration channel) and wants to stream those lines off-device.

## Keep the host's existing flow

Do not move configuration UI into the framework. A thin adapter reads the host's
own settings, builds a configuration, and owns one caster for the lifetime of the
session.

```mermaid
sequenceDiagram
    participant UI as Host debug UI
    participant Store as Host shared settings
    participant Adapter as Host LogCast adapter
    participant SDK as LCLogCaster
    UI->>Store: write on/off, source ID, group, port
    Adapter->>Store: read values at session startup
    Adapter->>SDK: configuration + start
    Adapter->>SDK: sendMessage for selected log lines
    Adapter->>SDK: stop at teardown
```

## Recommended adapter behaviour

1. Read the enable switch outside the framework. Do not create or start a caster
   when it is off.
2. Read the existing source ID, group, and port. If the ID is absent, generate
   one with `LCLogCastConfiguration.randomSourceIdentifier()`, persist it in the
   host's shared store, then pass it into the configuration.
3. Use `encryptionKey:` only with a receiver that applies the documented inverse
   transform over the same UTF-8 key bytes. Use `nil` for a deliberately
   clear-text receiver. A receiver that does not implement the documented
   transform cannot decode the payload, and there is no format negotiation.
4. Call `start` after the host's network path is up, and retain the caster for the
   session lifetime.
5. At the point where the host already emits a log line, call `sendMessage` only
   when the host's logging policy says that line should be cast.
6. Call `stop` on the host's teardown path, not only at process death.
7. Report start/send errors through the host's normal diagnostic path, but do not
   recursively cast those error logs — that is an easy way to build a feedback
   loop when the network is the thing that is broken.
8. Treat an immediate non-blocking send failure as a dropped diagnostic packet.
   Never add a synchronous retry loop on the logging path.

## Target and entitlement checklist

- Link `LogCast.framework` into every iOS target that calls it. For an app
  extension, follow the host's existing embedded-framework policy rather than
  assuming the main app's linkage applies.
- Hold `com.apple.developer.networking.multicast` in the relevant host target
  entitlements. The framework cannot carry or grant this entitlement, and Apple
  grants it by request.
- Add `NSLocalNetworkUsageDescription` when the host is subject to the
  local-network privacy prompt. Remember the permission is bound to the bundle
  identity: deleting and reinstalling resets the user's decision.
- Verify on a physical device over a real Wi-Fi or cellular path. Simulators and
  VPN routing may not reproduce multicast delivery at all.

## Suggested rollout order

1. Confirm the receiver supports the frame version and the key you intend to use.
2. Add the framework to one debug/internal target only.
3. Run sender and the old path side by side and diff what the receiver shows.
4. Verify source ID, framing, segmentation, entitlement behaviour, and teardown
   on a real device.
5. Remove the old in-app sender only after device evidence is captured.
6. Keep the old implementation behind a debug switch for one release if the
   rollout risk warrants it.
