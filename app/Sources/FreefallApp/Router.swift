import Foundation
import FreefallClient
import SwiftUI

struct RouterProfile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var base = ""
    var format = "chat"
    var model = ""
    var keyed = false
    var account: String { "ROUTER_\(id.uuidString)_API_KEY" }
    var endpoint: URL? {
        guard let c = URLComponents(string: base), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.scheme == "https" || (c.scheme == "http" && ["localhost","127.0.0.1","[::1]"].contains(host)),
              !base.contains("\\"), !base.contains("%"), !base.contains(" ") else { return nil }
        return c.url
    }
    static func all(_ d: UserDefaults) -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: d.data(forKey: "routers") ?? Data())) ?? []
    }
    static func active(_ d: UserDefaults) -> Self? {
        all(d).first { $0.id.uuidString == d.string(forKey: "activeRouter") }
    }
    func environment() -> [String:String] {
        guard endpoint != nil else { return [:] }
        var result = ["FREEFALL_ROUTER_BASE_URL": base, "FREEFALL_ROUTER_FORMAT": format]
        if keyed {
            guard let key = KeychainStore.read(account: account) else { return [:] }
            result["ROUTER_API_KEY"] = key
        }
        return result
    }
}

private final class NoRouterRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct RouterForm: View {
    @ObservedObject var state: AppState
    @ViewState private var draft = RouterProfile()
    @ViewState private var key = ""
    @ViewState private var models: [String] = []
    @ViewState private var note = ""
    @ViewState private var busy = false
    @ViewState private var deleting = false
    @ViewState private var profiles: [RouterProfile] = []
    private var saved: RouterProfile? { profiles.first { $0.id == draft.id } }
    private var reuse: Bool { saved?.base == draft.base && saved?.keyed == true && key.isEmpty }
    private var ready: Bool {
        draft.endpoint != nil && (reuse || !key.isEmpty || (draft.format == "chat" && saved?.keyed != true))
    }
    private func load(_ p: RouterProfile) {
        draft = p
        key = ""
        models = []
        note = ""
    }
    var body: some View {
        Section(header: FormHeader("Compatible APIs")) {
            HStack {
                Menu(saved?.name ?? "New router") {
                    ForEach(profiles) { p in Button(p.name) { load(p) } }
                    Button("New router") { load(RouterProfile()) }
                }
                Button("New") { load(RouterProfile()) }
                if saved != nil {
                    Button(role: .destructive) { deleting = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Delete router")
                        .confirmationDialog("Delete this profile and its saved key?", isPresented: $deleting) {
                            Button("Delete", role: .destructive) { remove() }
                        }
                }
            }
            TextField("Name", text: $draft.name, prompt: Text("Magpie"))
            Picker("API format", selection: $draft.format) {
                Text("OpenAI · Chat Completions").tag("chat")
                Text("OpenAI · Responses").tag("responses")
                Text("Anthropic · Messages").tag("anthropic")
            }
            TextField("Base URL", text: $draft.base, prompt: Text("http://127.0.0.1:3425/v1"))
            SecureField("API key", text: $key, prompt: Text(reuse ? "Saved in Keychain" : "Enter key"))
            HStack {
                TextField("Model ID", text: $draft.model, prompt: Text("Enter or choose a model"))
                if !models.isEmpty {
                    Menu("Choose") { ForEach(models, id: \.self) { m in Button(m) { draft.model = m } } }
                        .fixedSize()
                }
                Button("Fetch models") { request(list: true) }.disabled(!ready)
            }
            HStack {
                Button("Test connection") { request(list: false) }.disabled(!ready || draft.model.isEmpty)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Save & use") { save() }.buttonStyle(.borderedProminent)
                    .disabled(!ready || draft.model.isEmpty || draft.name.isEmpty)
            }
            if !note.isEmpty { Text(note).font(.callout).textSelection(.enabled) }
            Text("Use HTTPS or local HTTP, including /v1. Changing the URL requires a new key. Testing sends a short text prompt only. A router may forward your data to other providers.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(busy)
        .onAppear {
            profiles = RouterProfile.all(state.defaults)
            if let p = RouterProfile.active(state.defaults) { load(p) }
        }
        .onChange(of: draft.base) { _, _ in models = []; note = "" }
        .onChange(of: draft.format) { _, _ in models = []; note = "" }
        .onChange(of: draft.model) { _, _ in note = "" }
        .onChange(of: key) { _, _ in note = "" }
    }

    private func persist() {
        state.defaults.set(try? JSONEncoder().encode(profiles), forKey: "routers")
    }
    private func remove() {
        guard let p = saved else { return }
        if p.keyed && KeychainStore.has(account: p.account) && !KeychainStore.delete(account: p.account) {
            note = "Could not delete key."; return
        }
        if RouterProfile.active(state.defaults)?.id == p.id {
            state.defaults.removeObject(forKey: "activeRouter")
            if state.provider == "Router" { state.chooseModel("Demo") }
        }
        profiles.removeAll { $0.id == p.id }
        persist()
        load(profiles.first ?? RouterProfile())
    }
    private func save() {
        var p = draft
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        p.model = p.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ready, !p.name.isEmpty, !p.model.isEmpty,
              !profiles.contains(where: { $0.id != p.id && $0.name == p.name }) else {
            note = "Enter a unique name and a model ID."; return
        }
        if !key.isEmpty {
            guard KeychainStore.save(key, account: p.account) else { note = "Keychain save failed."; return }
            p.keyed = true
        }
        profiles.removeAll { $0.id == p.id }
        profiles.append(p)
        persist()
        state.defaults.set(p.id.uuidString, forKey: "activeRouter")
        state.provider = "Router"
        state.model = p.model
        load(p)
        note = "Active · " + p.name + " · " + p.model
        state.brainSettingsChanged()
        state.recordStatus()
    }

    private func request(list: Bool) {
        guard let base = draft.endpoint else { return }
        let secret = reuse ? KeychainStore.read(account: draft.account) : key
        guard let secret else { note = "Cannot read Keychain."; return }
        let anthropic = draft.format == "anthropic"
        let responses = draft.format == "responses"
        let path = anthropic ? "messages" : (responses ? "responses" : "chat/completions")
        var req = URLRequest(url: base.appendingPathComponent(list ? "models" : path), timeoutInterval: 60)
        if anthropic {
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            req.setValue(secret, forHTTPHeaderField: "x-api-key")
        } else if !secret.isEmpty {
            req.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        }
        if !list {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let input = [["role":"user", "content":"Reply with OK."]]
            var body: [String:Any] = ["model":draft.model,"stream":true]
            body[responses ? "input" : "messages"] = input
            body[responses ? "max_output_tokens" : "max_tokens"] = 256
            if responses { body["store"] = false }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        busy = true
        note = list ? "Loading models…" : "Testing…"
        Task { @MainActor in
            let session = URLSession(configuration: .ephemeral, delegate: NoRouterRedirect(), delegateQueue: nil)
            defer { busy = false; session.invalidateAndCancel() }
            do {
                let (data, response) = try await session.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(code) else { note = "HTTP \(code) · Check URL, key and model."; return }
                if list {
                    let json = try JSONSerialization.jsonObject(with: data) as? [String:Any]
                    let rows = json?["data"] as? [[String:Any]] ?? []
                    models = Array(Set(rows.compactMap { $0["id"] as? String })).sorted()
                    note = models.isEmpty ? "No models found. Enter a model ID manually." : "\(models.count) models available."
                } else {
                    let ok = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains { line in
                        guard line.hasPrefix("data:"), let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String:Any] else { return false }
                        if responses { return event["type"] as? String == "response.output_text.delta" && event["delta"] is String }
                        if anthropic { return (event["delta"] as? [String:Any])?["text"] is String }
                        let choice = (event["choices"] as? [[String:Any]])?.first
                        return (choice?["delta"] as? [String:Any])?["content"] is String
                    }
                    note = ok ? "Connected · Received model text." : "No model text received. Check API format."
                }
            } catch { note = "Request failed. Check the server and URL." }
        }
    }
}
