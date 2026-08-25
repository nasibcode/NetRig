import SwiftUI
import NetRig
import NetRigMock
import UniformTypeIdentifiers

struct GuideItem: Identifiable {
    var id: String
    var title: String
    var subtitle: String
}

struct GuidesView: View {
    private let gettingStarted: [GuideItem] = [
        GuideItem(id: "mock", title: "Same Endpoint, mock vs live", subtitle: "Swap Transport. Do not put a mock flag on the type."),
        GuideItem(id: "fragments", title: "Shared fixture fragments", subtitle: "$envelope and $ref instead of copying JSON."),
    ]
    private let behavior: [GuideItem] = [
        GuideItem(id: "headers", title: "Headers on every request", subtitle: "HeaderInterceptor merged onto the chain."),
        GuideItem(id: "whitelist", title: "Interceptor only for some IDs", subtitle: "EndpointMatcher.endpointIDs."),
        GuideItem(id: "retry", title: "Retry after 503", subtitle: "Scripted 503 then 200; RetryInterceptor recovers."),
        GuideItem(id: "cancel", title: "Cancel an in-flight call", subtitle: "Cancel the Task that called send."),
        GuideItem(id: "auth", title: "401 then token refresh", subtitle: "AuthInterceptor refreshes once and retries."),
    ]
    private let extra: [GuideItem] = [
        GuideItem(id: "pinning", title: "SPKI pinning", subtitle: "Dummy pin fails closed on live JSONPlaceholder."),
        GuideItem(id: "filter", title: "Filter observer events", subtitle: "InMemoryEventLog by phase."),
        GuideItem(id: "contract", title: "Fixture from a contract", subtitle: "Bundled OpenAPI first; paste is last resort."),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Each screen is one NetRig behavior. Read “You should see”, tap the button, then check Result and the Traffic tab.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Section("Start here") {
                    ForEach(gettingStarted) { item in
                        NavigationLink(item.title) {
                            guideView(item.id).navigationTitle(item.title)
                        }
                    }
                }
                Section("Client behavior") {
                    ForEach(behavior) { item in
                        NavigationLink(item.title) {
                            guideView(item.id).navigationTitle(item.title)
                        }
                    }
                }
                Section("Pinning, log, contracts") {
                    ForEach(extra) { item in
                        NavigationLink(item.title) {
                            guideView(item.id).navigationTitle(item.title)
                        }
                    }
                }
            }
            .navigationTitle("Guides")
        }
    }

    @ViewBuilder
    private func guideView(_ id: String) -> some View {
        switch id {
        case "headers": CommonHeadersLab()
        case "whitelist": WhitelistLab()
        case "retry": RetryLab()
        case "cancel": CancelLab()
        case "auth": AuthLab()
        case "pinning": PinningLab()
        case "mock": MockLiveLab()
        case "fragments": SharedFragmentsLab()
        case "filter": EventFilterLab()
        case "contract": ContractMockLab()
        default: Text("Unknown guide")
        }
    }
}

struct GuideChrome<Content: View>: View {
    var why: String
    var expect: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        Form {
            Section("Why this exists") {
                Text(why)
            }
            Section("You should see") {
                Text(expect)
            }
            content()
            Section("Result") {
                ResultPanel()
            }
        }
    }
}

struct CommonHeadersLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "Apps often attach a client name or request id to every call. That belongs on HeaderInterceptor, not copied into each Endpoint.",
            expect: "Raw JSON for user 1. The log’s redacted headers should include X-Common-Header (turn on body previews on Try it if you want more detail)."
        ) {
            Section {
                Button("GET /users/1 with X-Common-Header") {
                    Task {
                        await model.runRaw(
                            GetPlaceholderUser(),
                            extraInterceptors: [HeaderInterceptor(headers: ["X-Common-Header": "netrig-sample"])]
                        )
                    }
                }
            }
        }
    }
}

struct WhitelistLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "Some interceptors should not run on every Endpoint. Match on Endpoint.id (jsonplaceholder.user.get vs posts.create.post).",
            expect: "Listed call still succeeds. Unlisted CreatePost also succeeds, but it should not receive X-Only-Listed. Compare Traffic rows for the two ids."
        ) {
            Section {
                Button("Listed: GET user") {
                    send(GetPlaceholderUser())
                }
                Button("Unlisted: POST post") {
                    send(CreatePost(body: .init(title: "x", body: "y", userId: 1)))
                }
            }
        }
    }

    private func send<E: Endpoint>(_ endpoint: E) {
        let interceptor = HeaderInterceptor(
            headers: ["X-Only-Listed": "yes"],
            match: EndpointMatcher(endpointIDs: ["jsonplaceholder.user.get"])
        )
        Task { await model.runRaw(endpoint, extraInterceptors: [interceptor]) }
    }
}

struct RetryLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "Flaky 503s should not bubble up if RetryInterceptor is on the chain. This lab does not use the session Mock toggle; it injects a two-response Transport.",
            expect: "Decoded user name Recovered. Traffic shows failed (503) then succeeded; attempt 2. `.retried` is not emitted. refresh is not involved."
        ) {
            Section {
                Button("GET user: 503 then 200") {
                    Task {
                        let url = URL(string: "https://jsonplaceholder.typicode.com/users/1")!
                        let transport = ScriptedTransport(responses: [
                            DemoHTTP.json(["error": "unavailable"], status: 503, url: url),
                            DemoHTTP.json(["id": 1, "name": "Recovered", "email": "ok@example.com"], status: 200, url: url),
                        ])
                        await model.run(
                            GetPlaceholderUser(),
                            extraInterceptors: [RetryInterceptor(policy: RetryPolicy(maxAttempts: 3, baseDelay: .milliseconds(50), jitter: 0))],
                            transport: transport
                        )
                    }
                }
            }
        }
    }
}

struct CancelLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "Cancellation is cooperative: cancel the Task that called send. The fixture slow.demo.get waits 2500ms so you have time.",
            expect: "After Cancel, headline Cancelled (or Request cancelled). Traffic phase cancelled. Use Mock; live /delay/3 is not on JSONPlaceholder."
        ) {
            Section {
                Button("Start slow mock GET") {
                    model.useMock = true
                    Task { await model.runRaw(SlowDemo(), useMock: true) }
                }
                Button("Cancel", role: .destructive) {
                    model.cancelInFlight()
                }
                .disabled(!model.isRunning)
            }
        }
    }
}

struct AuthLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "AuthInterceptor sends a Bearer token, and on 401 calls refresh() once (coalesced), then retries the original request.",
            expect: "HTTP 200 body {\"ok\":true}. Result text includes refreshCount=1 and a refreshed-* token. First scripted response is 401."
        ) {
            Section {
                Button("Probe 401 → refresh → 200") {
                    Task {
                        model.tokenProvider.refreshCount = 0
                        model.tokenProvider.token = "expired-token"
                        let url = URL(string: "https://jsonplaceholder.typicode.com/status/401")!
                        let transport = ScriptedTransport(responses: [
                            DemoHTTP.json(["error": "unauthorized"], status: 401, url: url),
                            DemoHTTP.json(["ok": true], status: 200, url: url),
                        ])
                        await model.runRaw(
                            AuthProbe(),
                            extraInterceptors: [AuthInterceptor(provider: model.tokenProvider)],
                            transport: transport
                        )
                        model.lastDetail += "\nrefreshCount=\(model.tokenProvider.refreshCount) token=\(model.tokenProvider.token ?? "-")"
                    }
                }
            }
        }
    }
}

struct PinningLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "SPKI pinning checks the server public key. This sample uses a dummy pin so live TLS to JSONPlaceholder fails closed. Mock skips TLS.",
            expect: "Live + Enforced: Failed with Pinning failed (not Request cancelled). Live + Disabled: a real user JSON. This button does not leave the Try it Mock toggle stuck off."
        ) {
            Section {
                Button("Live GET user, pinning enforced") {
                    Task { await model.runRaw(GetPlaceholderUser(), useMock: false, pinningMode: .enforced) }
                }
                Button("Live GET user, pinning disabled") {
                    Task { await model.runRaw(GetPlaceholderUser(), useMock: false, pinningMode: .disabled) }
                }
            }
        }
    }
}

struct MockLiveLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "Mocks are a Transport, not a flag on Endpoint. GetPlaceholderUser stays the same type.",
            expect: "Mock: name from _shared/user.json (Ada Lovelace unless you edited the fixture). Live: JSONPlaceholder’s Leanne Graham (user 1). Compare Traffic mocked vs succeeded."
        ) {
            Section {
                Button("Send with MockTransport") {
                    model.useMock = true
                    Task { await model.run(GetPlaceholderUser(), useMock: true) }
                }
                Button("Send with URLSession") {
                    model.useMock = false
                    Task { await model.run(GetPlaceholderUser(), useMock: false) }
                }
            }
        }
    }
}

struct SharedFragmentsLab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GuideChrome(
            why: "user.profile.get.json uses $envelope: _shared/envelope.json and $ref: _shared/user.json so the sample and tests share one user object.",
            expect: "success: true and Ada’s name/email. Path is still /users/1; matching is by Endpoint.id user.profile.get."
        ) {
            Section {
                Button("Load composed profile (mock)") {
                    Task { await model.run(GetProfile(), useMock: true) }
                }
            }
        }
    }
}

struct EventFilterLab: View {
    @Environment(AppModel.self) private var model
    @State private var phase: NetworkEventPhase?

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Why this exists") {
                Text("InMemoryEventLog is the on-screen NetworkObserver. Filter by phase without leaving the sample.")
            }
            Section("You should see") {
                Text("Generate mixed traffic sends a known user GET (success/mocked) then a random path (live 404 or network error). Switch the picker; the list below is filtered.")
            }
            Section {
                Picker("Phase", selection: $phase) {
                    Text("All").tag(Optional<NetworkEventPhase>.none)
                    Text("Succeeded").tag(Optional.some(NetworkEventPhase.succeeded))
                    Text("Failed").tag(Optional.some(NetworkEventPhase.failed))
                    Text("Cancelled").tag(Optional.some(NetworkEventPhase.cancelled))
                    Text("Mocked").tag(Optional.some(NetworkEventPhase.mocked))
                }
                Button("Generate mixed traffic") {
                    Task {
                        await model.run(GetPlaceholderUser())
                        await model.runRaw(ConfigurableEndpoint(
                            id: "missing.fixture",
                            method: .get,
                            path: "/does-not-exist-\(UUID().uuidString)",
                            headers: HTTPHeaders(),
                            body: Data(),
                            encoding: .empty,
                            timeout: 5
                        ))
                    }
                }
            }
            Section("Events") {
                let events = model.log.filtered(phase: phase, endpoint: nil)
                if events.isEmpty {
                    Text("No events for this filter yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(events) { event in
                    EventRow(event: event)
                }
            }
        }
    }
}

struct ContractMockLab: View {
    @Environment(AppModel.self) private var model
    @State private var showImporter = false
    @State private var pasteText = ""
    @State private var showPaste = false

    var body: some View {
        Form {
            Section("Why this exists") {
                Text("SampleSource extracts a 200/201 example from OpenAPI, Postman, or JSON and composes a NetRig fixture. Prefer a file in the repo or an attached spec. Paste is last.")
            }
            Section("You should see") {
                Text("Bundled demo-openapi.json should produce JSON with endpointID user.profile.get and reused _shared fragments when the example matches.")
            }
            Section {
                Button("Use bundled OpenAPI") { loadBundled() }
                Button("Attach file…") { showImporter = true }
                Toggle("I only have JSON on the clipboard", isOn: $showPaste)
                if showPaste {
                    TextField("Paste JSON", text: $pasteText, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                    Button("Use pasted JSON") { loadPasted() }
                }
            }
            if !model.sourceUsed.isEmpty {
                Section("Source") {
                    Text(model.sourceUsed)
                        .font(.caption)
                }
            }
            if !model.composedFixtureJSON.isEmpty {
                Section("Composed fixture") {
                    Text(model.composedFixtureJSON)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .plainText, .data]) { result in
            if case .success(let url) = result {
                load(url: url)
            }
        }
    }

    private func loadBundled() {
        if let url = AppModel.openAPIURL() {
            load(url: url)
        } else {
            model.sourceUsed = "Bundled OpenAPI missing from Catalog/demo-openapi.json"
        }
    }

    private func loadPasted() {
        do {
            let data = Data(pasteText.utf8)
            let example = try SampleSource.extract(data: data, filename: "paste.json")
            compose(example)
        } catch {
            model.sourceUsed = error.localizedDescription
        }
    }

    private func load(url: URL) {
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let example = try SampleSource.extract(data: data, filename: url.lastPathComponent, preferredPath: "/users/1", preferredMethod: "GET")
            compose(example)
        } catch {
            model.sourceUsed = error.localizedDescription
        }
    }

    private func compose(_ example: ExtractedExample) {
        do {
            let directory = AppModel.fixturesURL() ?? Bundle.main.resourceURL!
            let index = (try? FixtureIndex.build(directory: directory)) ?? FixtureIndex(
                fixtures: [],
                sharedFragments: ["_shared/user.json", "_shared/envelope.json"],
                commonEnvelopeKeys: ["data", "error", "success"]
            )
            let document = SampleSource.composeFixture(endpointID: "user.profile.get", example: example, index: index)
            let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
            model.composedFixtureJSON = String(decoding: data, as: UTF8.self)
            model.sourceUsed = example.sourceDescription
        } catch {
            model.sourceUsed = error.localizedDescription
        }
    }
}
