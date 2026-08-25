# NetRig developer guide

This document is the reference for people and agents working in this repo. It describes how the SDK is put together, how an app should call it, and how mocks and sample discovery work.

## What NetRig is

NetRig is a Swift 6 layer over `URLSession`. Apps describe each HTTP call as an `Endpoint` value, send it through `NetRigClient`, and optionally observe or mock the same call without changing the endpoint type.

| Product | Import | Role |
| --- | --- | --- |
| `NetRig` | App Store / production | Client, encoding, interceptors, pinning, `NetworkObserver` |
| `NetRigMock` | Tests and DEBUG | JSON fixtures, `MockTransport`, contract sample extraction |
| Sample app | `SampleApp/NetRigSample.xcodeproj` | Try it / Guides / Traffic sandbox |

Platforms: iOS 17+, macOS 14+. Language: Swift 6, strict concurrency. UI in the sample uses Observation (`@Observable`). Tests use Swift Testing (`swift test`).

## Repository map

```
Package.swift
Sources/NetRig/            Core library
Sources/NetRigMock/        Mock library (depends on NetRig)
Tests/NetRigTests/         Unit tests + copied Fixtures/Contracts
Fixtures/                  Canonical mock JSON (tests and sample copy this tree)
Catalog/                   Endpoint list, fixture index, demo OpenAPI
SampleApp/                 iOS sample (bundle ID com.netrig.sample)
docs/DEVELOPER.md          This file
docs/dump/                 Decision and experiment log
.cursor/skills/netrig-mock Agent recipe for new APIs
```

## Request path

```
App  →  NetRigClient.send(endpoint)
     →  RequestEncoder (URL, method, headers, body)
     →  Interceptor chain (headers, auth, retry, observer, …)
     →  Transport (URLSessionTransport or MockTransport)
     →  Decode E.Response  or  NetRigError
```

`NetRigClient` is an `actor`. Public types used across tasks are `Sendable`. Cancellation is cooperative: cancel the `Task` that called `send`.

## Defining an endpoint

`path` is the URL shape. `id` is the stable product name of the call (`user.profile.get`). Use both: mocks, logs, and interceptor allowlists key off `id`; the HTTP stack uses method + path.

```swift
import NetRig

struct GetProfile: Endpoint {
    typealias RequestBody = EmptyBody
    typealias Response = Profile          // Decodable & Sendable
    var id: EndpointID { "user.profile.get" }
    var method: HTTPMethod { .get }
    var path: String { "/v1/me" }
}
```

Optional members (defaults exist): `query`, `headers`, `encoding`, `timeout`, `cachePolicy`, `retryPolicy`, `interceptorWhitelist`, `excludeInterceptorIDs`.

`BodyEncoding`: `json`, `urlForm`, `multipart(boundary:)`, `empty`, `raw`. GET/HEAD default to empty body.

JSON coding is **per client**, not per `Endpoint`. `RequestEncoder` defaults to ISO-8601 dates, Base64 `Data`, and snake_case keys (`userId` ↔ `user_id`). Pass a different mapping, or a fully custom `JSONEncoder` / `JSONDecoder`, on `NetRigConfiguration.encoder`:

```swift
let camelClient = NetRigClient(
    configuration: .live(
        baseURL: URL(string: "https://api.example.com")!,
        encoder: RequestEncoder(keyMapping: .identity)
    )
)

let custom = JSONDecoder()
custom.keyDecodingStrategy = .custom { keys in keys.last! }
let client = NetRigClient(
    configuration: NetRigConfiguration(
        baseURL: URL(string: "https://api.example.com")!,
        encoder: RequestEncoder(jsonEncoder: RequestEncoder.makeJSONEncoder(keyMapping: .identity), jsonDecoder: custom)
    )
)
```

`JSONKeyMapping`: `.snakeCase` (default), `.identity`. `JSONDateMapping`: `.iso8601` (default), `.secondsSince1970`, `.millisecondsSince1970`, `.deferredToDate`. `JSONDataMapping`: `.base64` (default), `.deferredToData`. Per-type `CodingKeys` on a model still override the client strategy for that type.

`EndpointID` convention: `{resource}.{action}.{method}` so it stays stable if the path version changes.

## Building a client

Production (live network):

```swift
import NetRig

let client = NetRigClient(
    configuration: .live(baseURL: URL(string: "https://api.example.com")!)
)
let profile = try await client.send(GetProfile())
```

Or assemble `NetRigConfiguration` yourself: `baseURL`, `defaultHeaders`, `timeout`, `interceptors`, `transport`, `pinning`, `observers`, `encoder`, `logLevel`, `redactor`.

APIs on the client:

- `send` — decode `E.Response`; throws `NetRigError.http` for non-2xx
- `sendRaw` — `Data` + `URLResponse`

There is no `download` / `upload` on `NetRigClient`. `Transport.perform` is data-in/data-out. Fake progress wrappers were removed; add real `URLSession` file tasks later if an app needs them.

Errors: `invalidURL`, `encoding`, `transport`, `http`, `decoding`, `cancelled`, `pinning`, `retryExhausted`, `unmatchedMock`, `fixture`, `refreshReturnedNil`, `refreshFailed`, `stillUnauthorized`.

## Interceptors

Order is the array you pass. Each interceptor sees `PreparedRequest` and may call `next`. If you do not insert `ObserverInterceptor`, the client appends one when `observers` is non-empty.

Built-ins:

| Type | `InterceptorID` | Behavior |
| --- | --- | --- |
| `HeaderInterceptor` | `headers` | Merge extra headers |
| `AuthInterceptor` | `auth` | Bearer (or custom) token; on 401 refresh once via `AuthRefreshGate`, then retry; refresh is coalesced. `refresh()` must persist the token for later `accessToken()` calls. Nil refresh → `refreshReturnedNil`; provider throw → `refreshFailed`; second 401 → `stillUnauthorized`. |
| `RetryInterceptor` | `retry` | Exponential backoff + jitter; `Retry-After`; default retries idempotent methods and selected status codes. Uses `Endpoint.retryPolicy` when set, otherwise the interceptor’s `policy`. Does not retry `.pinning` or auth-refresh errors. |
| `ObserverInterceptor` | `observer` | Emits `NetworkEvent` (redacted headers) |

Apply only to some calls with `EndpointMatcher` (ids, path prefixes, hosts, methods) and/or `excludeInterceptorIDs` on the endpoint.

`RetryDecision`: `.retry(after:)`, `.doNotRetry`, `.cancel`.

## Pinning

`PinningPolicy` + `SPKITrustEvaluator` on the `URLSession` delegate.

- `disabled` — system trust
- `reportOnly` — mismatch still trusts (for staging)
- `enforced` — mismatch cancels the challenge and `send` throws `NetRigError.pinning` (`pinningFailed` event; pin material is not logged)

Pins are RFC 7469 SHA-256 of **SubjectPublicKeyInfo** DER (the same `pin-sha256` OpenSSL/OkHttp use), per host, with optional subdomain matching and backup pins. Do not hash `SecKeyCopyExternalRepresentation` bytes. Apple `NSPinnedDomains` in the app Info.plist can sit alongside this; the SDK does not replace ATS.

## Observing requests

Implement `NetworkObserver` and pass instances in `NetRigConfiguration.observers`.

Shipped:

- `OSLogObserver` — `Logger(subsystem:category:)`
- `InMemoryEventLog` — `@MainActor` `@Observable` list for UI
- `CompositeObserver` — fan-out

`NetworkEvent` includes phase (`started`, `succeeded`, `failed`, `retried`, `cancelled`, `mocked`, `pinningFailed`), endpoint id, method, URL, status, duration, attempt, redacted headers, optional body preview at `NetworkLogLevel.debug`.

`HeaderRedactor` strips `Authorization`, cookies, and configured keys before observers see the event. Map events into any analytics product in the **app** target if you need that.

## Mocks

Do not put a mock flag on the `Endpoint`. Swap transport when constructing the client.

```swift
import NetRig
import NetRigMock

let store = try FixtureStore(bundle: .main, subdirectory: "Fixtures")
let client = NetRigClient(
    configuration: .mocked(
        baseURL: URL(string: "https://api.example.com")!,
        store: store
    )
)
try await client.send(GetProfile())
```

Matching: `endpointID` first, then method + path. Unmatched: `.fail` or `.passthrough` (needs a live `Transport`). Limit with `MockScope.endpointIDs`.

Keep JSON in **repo `Fixtures/`**. Tests load that directory from the repo via `#filePath` (not a copied test-bundle resource). The sample Xcode target copies `../../Fixtures` and `Catalog/demo-openapi.json`. Do not author a second tree under SampleApp. Production apps that import only `NetRig` do not get any fixture JSON.

`FixtureStore` resolves `$ref` / `$envelope` / `bodyFile` before decode. The same resolved JSON is used in the sample and in tests.

`FixtureIndex` scans a directory and can write `Catalog/fixture-index.json` so tools can see existing envelopes and shared fragments without compiling Swift. `Catalog/endpoints.json` must list every fixture `endpointID`.

See [Fixtures/SCHEMA.md](../Fixtures/SCHEMA.md). Composition:

```json
{
  "endpointID": "user.profile.get",
  "match": { "method": "GET", "path": "/v1/me" },
  "status": 200,
  "body": {
    "$envelope": "_shared/envelope.json",
    "data": {
      "$ref": "_shared/user.json",
      "avatarURL": "https://cdn.example/me.png"
    }
  }
}
```

## Adding a new API (sample discovery)

`SampleSource` classifies bytes as OpenAPI, Postman, raw JSON, NetRig fixture, or unknown, then extracts a 200/201 example.

Order (first match wins):

1. Files attached in the current chat
2. Example already inside that spec
3. Contract files in the repo (`openapi.yaml`, `swagger.json`, `Catalog/`, `Contracts/`, `docs/api/`)
4. JSON in the message text
5. Otherwise scaffold `body: null` — do not invent fields

If several examples remain, name path + method or ask; do not pick silently. Images are not a JSON source.

The Cursor skill [`.cursor/skills/netrig-mock/SKILL.md`](../.cursor/skills/netrig-mock/SKILL.md) is the checklist: extract → reuse `_shared` → write `Endpoint`, fixture, catalog row, decode test.

`SampleSource.composeFixture` overlays new keys from the example onto existing fragments.

## Sample app

Open **`SampleApp/NetRigSample.xcodeproj`** (not the Swift package as the run target). Bundle ID: `com.netrig.sample`. Info.plist is [SampleApp/NetRigSample/Info.plist](../SampleApp/NetRigSample/Info.plist). The target copies repo `Fixtures/` and `Catalog/demo-openapi.json` (not a second JSON tree, and not a folder named `Resources`).

The sample is a sandbox, not a product UI:

| Tab | Purpose |
| --- | --- |
| **Try it** | Mock vs live, canned calls (user, profile envelope, create post, slow GET), or any method + path against JSONPlaceholder |
| **Guides** | One screen per behavior (transport swap, `$ref` fixtures, headers, matcher, retry, cancel, 401 refresh, pinning, event filter, OpenAPI → fixture) with “you should see” copy |
| **Traffic** | `InMemoryEventLog` (same events as `OSLog` subsystem `NetRig.Sample`) |

If the simulator says **Missing bundle ID**, clean build, delete the old app from the simulator, and run this xcodeproj. Do not copy a folder named `Resources` into the app target.

## Testing

```
swift test
```

Tests load repo `Fixtures/` and `Catalog/` from disk (`#filePath` in `NetRigTests.swift`). Do not copy JSON into the test target. Every fixture has a decode test; `Catalog/endpoints.json` IDs must match fixture `endpointID`s.

## Related files

- [README.md](../README.md) — short start
- [docs/dump/README.md](dump/README.md) — how we log experiments
- [Catalog/endpoints.json](../Catalog/endpoints.json)
- [AGENTS.md](../AGENTS.md)
