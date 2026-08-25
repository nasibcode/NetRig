# 2026-08-25 — Client-owned JSON key mapping

## Context

JSON encode/decode used snake_case and ISO-8601 as hardcoded defaults on `RequestEncoder`. APIs are not always snake_case.

## Tried

- Leave only “pass a custom JSONEncoder” — already possible, but easy to miss.
- First-class `JSONKeyMapping` / `JSONDateMapping` / `JSONDataMapping` on `RequestEncoder`, plus `init(jsonEncoder:jsonDecoder:)` for `.custom` strategies.

## Outcome

Kept snake_case + ISO-8601 + Base64 `Data` as defaults. Client sets mappings on `NetRigConfiguration.encoder` (also on `.live` / `.mocked`). Coding is still per client, not per Endpoint.

## Files

- `Sources/NetRig/RequestEncoder.swift`, `NetRigClient.swift`
- `Sources/NetRigMock/MockTransport.swift`
- `Tests/NetRigTests/NetRigTests.swift`
- `docs/DEVELOPER.md`, `README.md`
