# 2026-08-25 — Initial stack

## Context

First implementation of NetRig as a Swift package plus an iOS sample.

## Stack kept

- Swift 6, iOS 17 / macOS 14, SPM products `NetRig` and `NetRigMock`
- `URLSession` as the live `Transport` (no third-party HTTP client)
- OkHttp-style interceptor chain (`intercept(_:next:)`)
- SPKI (public-key) pinning with `disabled` / `reportOnly` / `enforced`
- `NetworkObserver` + `OSLogObserver` + `InMemoryEventLog` (Observation)
- Mocks via `MockTransport` + JSON in the app/test bundle; match `Endpoint.id` to `endpointID`
- Fixture composition: `$ref`, `$envelope`, `Fixtures/_shared`
- Contract sample discovery: `SampleSource` (OpenAPI JSON, Postman, raw JSON); paste is last resort
- Swift Testing; sample Xcode project at `SampleApp/NetRigSample.xcodeproj`
- Agent skill: `.cursor/skills/netrig-mock`

## Options not used

- Extra SPM products for pinning, observers, or mock-authoring tools — features live in Core, Mock, or repo files
- Leaf-certificate pinning as the default (breaks on rotation; SPKI + backup pins kept instead)
- Global `URLProtocol.registerClass` for mocks (session-scoped transport swap instead)
- Per-request mock filename on `send` (transport swap only)
- Swift macros for endpoint registration
- First-class WebSocket / GraphQL transports
- CocoaPods

## Outcome

Kept the stack above. Tests: `swift test`. Sample: iOS simulator via the Xcode project.
