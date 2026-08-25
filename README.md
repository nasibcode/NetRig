# NetRig

Swift 6 networking package: typed endpoints, interceptors, SPKI pinning, request observers, and JSON mocks shared between DEBUG apps and tests.

**Docs:** [docs/DEVELOPER.md](docs/DEVELOPER.md) (how it works) · [docs/dump/](docs/dump/README.md) (what we tried) · [AGENTS.md](AGENTS.md) (agent checklist)

## Products

- **NetRig** — production client (no fixture JSON)
- **NetRigMock** — `FixtureStore` and `MockTransport` (still no bundled JSON)
- **SampleApp** — `SampleApp/NetRigSample.xcodeproj` (bundle id `com.netrig.sample`; copies repo `Fixtures/` for DEBUG)

## Quick start

Production:

```swift
import NetRig

let client = NetRigClient(
    configuration: .live(
        baseURL: URL(string: "https://api.example.com")!,
        encoder: RequestEncoder(keyMapping: .snakeCase) // or .identity
    )
)
try await client.send(GetProfile())
```

DEBUG / tests (same `send`, different transport):

```swift
import NetRigMock

let store = try FixtureStore(bundle: .main, subdirectory: "Fixtures")
let client = NetRigClient(
    configuration: .mocked(baseURL: URL(string: "https://api.example.com")!, store: store)
)
```

`GetProfile().id` must match `"endpointID"` in repo `Fixtures/`. Production targets import `NetRig` only so those JSON files are not in the App Store binary.

## Requirements

iOS 17+ / macOS 14+, Swift 6.

```
swift test
```

Open **`SampleApp/NetRigSample.xcodeproj`** (not the package) and run on a simulator. Tabs: **Try it** (mock vs live, canned or custom JSONPlaceholder calls), **Guides** (one behavior each), **Traffic** (observer events). New APIs: [`.cursor/skills/netrig-mock`](.cursor/skills/netrig-mock/SKILL.md).
