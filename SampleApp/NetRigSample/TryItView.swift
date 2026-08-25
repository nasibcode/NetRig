import SwiftUI
import NetRig

enum TryRecipe: String, CaseIterable, Identifiable {
    case user
    case profile
    case createPost
    case slow
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .user: "GET user"
        case .profile: "GET profile envelope"
        case .createPost: "POST create post"
        case .slow: "Slow GET (then cancel)"
        case .custom: "Custom request"
        }
    }

    var summary: String {
        switch self {
        case .user:
            "Typed GetPlaceholderUser. Mock returns Fixtures/_shared/user.json. Live returns JSONPlaceholder /users/1. Same Endpoint either way."
        case .profile:
            "Typed GetProfile expects { success, data }. Mock wraps _shared/envelope.json. Live JSONPlaceholder is a bare user object, so decode should fail — that is the point."
        case .createPost:
            "Typed CreatePost. Works mocked and live (JSONPlaceholder echoes a post with an id)."
        case .slow:
            "Mock waits ~2.5s (fixture delay). Hit Cancel while it runs. Live /delay/3 is not a JSONPlaceholder route, so use Mock."
        case .custom:
            "Build one HTTP call: method + path on jsonplaceholder.typicode.com, paste extra headers as a JSON object, optional JSON body. Custom id is sample.custom, so mock usually passthroughs to the live host."
        }
    }
}

struct TryItView: View {
    @Environment(AppModel.self) private var model
    @State private var recipe: TryRecipe = .user
    @State private var method = HTTPMethod.get
    @State private var path = "/users/1"
    @State private var extraHeadersText = ""
    @State private var bodyText = ""
    @State private var encoding = BodyEncoding.json
    @State private var timeout: Double = 15
    @State private var postTitle = "Hello from NetRig"
    @State private var postBody = "Same send() for mock and live."

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Text("This app is a sandbox for the NetRig client. Toggle Mock vs Live, send a call, then open Traffic to see observer events.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section("Transport") {
                    Picker("Mode", selection: $model.useMock) {
                        Text("Mock fixtures").tag(true)
                        Text("Live network").tag(false)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Include body previews in the log", isOn: $model.includeBodies)
                    Text(model.useMock
                         ? "MockTransport matches Endpoint.id to bundled JSON. Unmatched paths fall through to JSONPlaceholder."
                         : "URLSession to jsonplaceholder.typicode.com. Needs the simulator network.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("What to send") {
                    Picker("Call", selection: $recipe) {
                        ForEach(TryRecipe.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Text(recipe.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                recipeFields

                Section {
                    Button(model.isRunning ? "Sending…" : "Send") {
                        Task { await send() }
                    }
                    .disabled(model.isRunning || customJSONBlocksSend)
                    if customJSONBlocksSend {
                        Text("Fix invalid JSON in headers or body before sending.")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if model.isRunning {
                        Button("Cancel in-flight Task", role: .destructive) {
                            model.cancelInFlight()
                        }
                    }
                }

                Section("Result") {
                    ResultPanel()
                }
            }
            .navigationTitle("Try it")
        }
    }

    @ViewBuilder
    private var recipeFields: some View {
        switch recipe {
        case .user, .profile, .slow:
            EmptyView()
        case .createPost:
            Section("Post fields") {
                TextField("Title", text: $postTitle)
                TextField("Body", text: $postBody, axis: .vertical)
            }
        case .custom:
            customRequestFields
        }
    }

    @ViewBuilder
    private var customRequestFields: some View {
        Section("URL") {
            Picker("Method", selection: $method) {
                ForEach([HTTPMethod.get, .post, .put, .patch, .delete], id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.menu)
            LabeledContent("Path") {
                TextField("/users/1", text: $path)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
            }
            Text("Full URL: https://jsonplaceholder.typicode.com\(normalizedPath)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }

        Section {
            CompactJSONEditor(
                text: $extraHeadersText,
                placeholder: "{\"X-Request-Id\":\"abc-123\",\"Accept\":\"application/json\"}"
            )
        } header: {
            Text("Extra headers")
        } footer: {
            Text(headersFooter)
        }

        if methodAllowsBody {
            Section {
                Picker("Encoding", selection: $encoding) {
                    Text("JSON").tag(BodyEncoding.json)
                    Text("Form").tag(BodyEncoding.urlForm)
                    Text("Raw").tag(BodyEncoding.raw)
                    Text("No body").tag(BodyEncoding.empty)
                }
                if encoding != .empty {
                    CompactJSONEditor(
                        text: $bodyText,
                        placeholder: "{\"title\":\"foo\",\"body\":\"bar\",\"userId\":1}"
                    )
                }
            } header: {
                Text("Body")
            } footer: {
                Text(bodyFooter)
            }
        } else {
            Section("Body") {
                Text("\(method.rawValue) does not send a body. Switch method to POST, PUT, or PATCH to attach JSON or form data.")
                    .foregroundStyle(.secondary)
            }
        }

        Section("Timeout") {
            VStack(alignment: .leading) {
                Text("\(Int(timeout)) seconds")
                Slider(value: $timeout, in: 1...60, step: 1)
            }
        }
    }

    private var methodAllowsBody: Bool {
        method != .get && method != .head
    }

    private var normalizedPath: String {
        path.hasPrefix("/") ? path : "/" + path
    }

    private var headerJSONStatus: JSONPasteStatus {
        JSONPaste.status(extraHeadersText, requireObject: true)
    }

    private var bodyJSONStatus: JSONPasteStatus {
        JSONPaste.status(bodyText, requireObject: encoding == .urlForm)
    }

    private var customJSONBlocksSend: Bool {
        guard recipe == .custom else { return false }
        if case .invalid = headerJSONStatus { return true }
        if methodAllowsBody, encoding != .empty, case .invalid = bodyJSONStatus { return true }
        return false
    }

    private var extraHeaders: HTTPHeaders {
        JSONPaste.headers(from: extraHeadersText)
    }

    private var headersFooter: String {
        switch headerJSONStatus {
        case .empty:
            "Optional. Paste a JSON object of header names to values. Empty is fine. X-Client: NetRigSample is already on every request."
        case .validObject(count: let count):
            "Valid JSON. \(count) header\(count == 1 ? "" : "s") will be sent. Duplicate names: last wins."
        case .validValue:
            "Valid JSON, but headers must be an object { \"Name\": \"value\" }."
        case .invalid(let message):
            "\(message) Fix the JSON or clear the field. Extra headers will not be sent."
        }
    }

    private var bodyFooter: String {
        let jsonNote: String
        switch bodyJSONStatus {
        case .empty:
            jsonNote = "Paste JSON in the box."
        case .validObject, .validValue:
            jsonNote = "Valid JSON."
        case .invalid(let message):
            jsonNote = message
        }
        switch encoding {
        case .json:
            return "\(jsonNote) Sent as UTF-8 body bytes."
        case .urlForm:
            return "\(jsonNote) Must be a JSON object; NetRig encodes it as form fields."
        case .raw:
            return "\(jsonNote) Sent as UTF-8 with no extra Content-Type."
        case .empty:
            return "The body field is ignored."
        case .multipart:
            return "Not used in this sandbox."
        }
    }

    private func send() async {
        switch recipe {
        case .user:
            await model.run(GetPlaceholderUser())
        case .profile:
            await model.run(GetProfile())
        case .createPost:
            await model.run(CreatePost(body: .init(title: postTitle, body: postBody, userId: 1)))
        case .slow:
            await model.runRaw(SlowDemo())
        case .custom:
            let resolvedEncoding: BodyEncoding
            if method == .get || method == .head || encoding == .empty {
                resolvedEncoding = .empty
            } else if encoding == .json {
                resolvedEncoding = .raw
            } else {
                resolvedEncoding = encoding
            }
            await model.runRaw(ConfigurableEndpoint(
                id: EndpointID("sample.custom"),
                method: method,
                path: normalizedPath,
                headers: extraHeaders,
                body: Data(bodyText.utf8),
                encoding: resolvedEncoding,
                timeout: timeout
            ))
        }
    }
}

private enum JSONPasteStatus: Equatable {
    case empty
    case validObject(count: Int)
    case validValue
    case invalid(String)
}

private enum JSONPaste {
    static func status(_ text: String, requireObject: Bool) -> JSONPasteStatus {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        guard let data = trimmed.data(using: .utf8) else {
            return .invalid("Invalid JSON.")
        }
        do {
            let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            if let object = value as? [String: Any] {
                return .validObject(count: object.count)
            }
            if requireObject {
                return .invalid("Must be a JSON object { \"key\": \"value\" }.")
            }
            return .validValue
        } catch {
            return .invalid("Invalid JSON.")
        }
    }

    static func headers(from text: String) -> HTTPHeaders {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return HTTPHeaders()
        }
        var fields: [String: String] = [:]
        for (key, value) in object {
            fields[key] = stringify(value)
        }
        return HTTPHeaders(fields)
    }

    private static func stringify(_ value: Any) -> String {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        case is NSNull:
            return ""
        default:
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value),
               let string = String(data: data, encoding: .utf8) {
                return string
            }
            return String(describing: value)
        }
    }
}

private struct CompactJSONEditor: View {
    @Binding var text: String
    var placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(.footnote, design: .monospaced))
                .frame(height: 72)
                .scrollContentBackground(.hidden)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 6)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct ResultPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.lastHeadline)
                    .font(.headline)
                if model.isRunning {
                    ProgressView()
                }
            }
            Text(model.lastDetail)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let event = model.log.events.first {
                Text("Latest event: \(event.phase.rawValue) · \(event.endpointID.rawValue) · \(event.statusCode.map(String.init) ?? "no status")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
