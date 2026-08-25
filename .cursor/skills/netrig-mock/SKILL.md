---
name: netrig-mock
description: >-
  Add or update a NetRig Endpoint and mock fixture. Use when the user adds an API,
  attaches OpenAPI/Postman/JSON, or asks for a mock. Discover sample JSON; do not
  require paste. Reuse Fixtures/_shared fragments when shapes match.
---

# NetRig mock from contract

You are helping a team that uses the NetRig Swift package (`NetRig` + `NetRigMock`). Full behavior: [docs/DEVELOPER.md](../../../docs/DEVELOPER.md).

## Never invent a response body

Discover a sample JSON in this order (first match wins):

1. Files attached in this chat (OpenAPI YAML/JSON, Postman collection, raw JSON, existing NetRig fixture).
2. A `200`/`201` `example` / `examples` already inside that spec. If several remain after filtering by the path+method the user named, list them and ask which one.
3. Contract files already in the repo: `openapi.yaml`, `openapi.json`, `swagger.json`, `Catalog/`, `Contracts/`, `docs/api/`.
4. A JSON object in the chat message (fenced or raw) — only if 1–3 found nothing.
5. If nothing: scaffold `Endpoint` + a fixture with `"body": null`. Tell the user what to attach. Do not fabricate fields.

Figma or screenshots are not a JSON source.

## Reuse existing mocks

Read `Catalog/fixture-index.json`, `Fixtures/_shared/`, and similar fixtures.

- If the sample uses the same envelope keys as most fixtures (`data`, `error`, `success`), wrap with `"$envelope": "_shared/envelope.json"`.
- If a nested object matches `_shared/user.json` (id/name/email) or another fragment, use `"$ref"` and overlay only new fields from the sample.
- Only author keys that appear in the extracted example.

## Also write

- Swift `Endpoint` with a stable `EndpointID` (`resource.action.method`)
- `Fixtures/<id>.json` only in repo `Fixtures/` (never copy into Tests or SampleApp)
- Catalog row in `Catalog/endpoints.json` — do not add an Endpoint without this row
- Decode test against the resolved fixture (`everyFixtureBodyDecodes` mapping)
- Update `Catalog/fixture-index.json` (regenerate from `FixtureIndex.build`) if new fixtures or shared fragments appear

If the user asks for an Endpoint and Catalog is not updated, stop and add the row. Consuming apps swap transport; they do not pass a filename into `send`:

```swift
transport: MockTransport(store: try FixtureStore(bundle: .main, subdirectory: "Fixtures"))
```
