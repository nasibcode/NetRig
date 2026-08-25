# 2026-08-25 — Honest slice (fixtures, catalog, refresh errors, transfers)

## Context

Tighten the existing SDK: one fixture tree, complete Catalog, typed auth-refresh errors, honest transfer APIs, decode test per fixture. No new interceptor.

## Tried / rejected

- SPM `resources: [.copy("../../Fixtures")]` — resources must live under the test target path
- Symlink `Tests/NetRigTests/Fixtures` → repo tree — `swift test` copies the symlink into the bundle; relative `../../Fixtures` is not a directory there
- Keep `download` / `upload` as `sendRaw` + `Data.write` / fake 0–100% progress — public API would still lie
- Copy JSON into `SampleApp/.../SampleData` or a folder named `Resources` — already rejected (sample-bundle-id, try-tabs)

## Kept

- Repo `Fixtures/` is the only authoring tree
- Tests read repo `Fixtures/` and `Catalog/` from disk via `#filePath` (SPM cannot copy resources from outside the test target; a symlink copied into the test bundle is broken)
- Sample target copies `../../Fixtures` and `Catalog/demo-openapi.json`
- Deleted duplicate `SampleData/` and leftover `Resources/` JSON
- `Catalog/endpoints.json` lists all six fixture IDs
- `NetRigError.refreshReturnedNil`, `.refreshFailed`, `.stillUnauthorized`
- Removed `NetRigClient.download` / `upload` and `TransferProgress`

## Follow-up

Real `URLSession` download/upload on `Transport` if a product needs file transfers.

## Files

- `Sources/NetRig/{NetRigError,NetRigClient,Interceptors}.swift`
- `Sources/NetRigMock/FixtureIndex.swift`
- `Catalog/`, `Tests/NetRigTests/`, `SampleApp/`, `docs/DEVELOPER.md`, `README.md`
