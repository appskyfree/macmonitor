import SwiftUI
import AppKit

struct CopyAsk {
    let servers: [Server]
    let target: Client
}

/// The add or edit form that is open.
struct Editing: Identifiable {
    let client: Client
    let original: Server?
    var id: String { client.name + "/" + (original?.name ?? "") }
}


final class MCPModel: ObservableObject {
    static let shared = MCPModel()
    @Published var groups: [(client: Client, servers: [Server], error: String)] = []
    @Published var selected = ""
    @Published var search = ""
    @Published var ask: CopyAsk?
    @Published var deleteAsk: Server?
    @Published var message = ""
    @Published var results: [String: (ok: Bool, message: String)] = [:]
    @Published var testing: Set<String> = []
    @Published var formResult: (ok: Bool, message: String)?
    @Published var signIns: [String: String] = [:]     // Codex server name → auth status
    @Published var connecting: [String: Process] = [:]
    @Published var listed: [String: String] = [:]     // "app/server" → status, for OpenCode and Kilo
    @Published var links: [String: URL] = [:]         // sign-in pages waiting for you

    // the add / edit form
    @Published var editing: Editing?
    @Published var name = ""
    @Published var online = false
    @Published var command = ""
    @Published var arguments = ""
    @Published var address = ""
    @Published var keys = ""
    @Published var apiKey = ""
    @Published var showApiKey = false
    @Published var showKeys = false
    @Published var formError = ""
    @Published var testAsk: Server?
    @Published var formTestAsk: Server?
    var formRunConfirmed = false

    private let reading = DispatchQueue(label: "mcp.read", qos: .userInitiated)

    var targets: [Client] { groups.map(\.client).filter(\.canReceive) }
    var group: (client: Client, servers: [Server], error: String)? {
        groups.first { $0.client.name == selected } ?? groups.first
    }

    /// Read away from the screen thread: macOS can hold up a read of another app's files.
    func load() {
        reading.async {
            let found: [(client: Client, servers: [Server], error: String)] = clients().map { client in
                do { return (client, try servers(of: client), "") }
                catch {
                    return (client, [], "The settings of \(client.name) could not be read because the file is not valid. Open it and fix it first.")
                }
            }
            DispatchQueue.main.async {
                self.groups = found
                self.loadListed()
                if !found.contains(where: { $0.client.name == self.selected }) {
                    self.selected = (found.first { !$0.servers.isEmpty } ?? found.first)?.client.name ?? ""
                }
            }
        }
    }

    func loadSignIns() {
        DispatchQueue.global().async {
            let found = codexSignIns()
            DispatchQueue.main.async { self.signIns = found }
        }
    }

    /// Asks OpenCode and Kilo which of their servers are signed in.
    func loadListed() {
        for group in groups where ["OpenCode", "Kilo"].contains(group.client.name) && !group.servers.isEmpty {
            let app = group.client.name, names = group.servers.map(\.name)
            guard let tool = loginTool(group.client) else { continue }
            DispatchQueue.global().async {
                let found = toolSignIns(tool, names: names)
                DispatchQueue.main.async { for (name, status) in found { self.listed[app + "/" + name] = status } }
            }
        }
    }

    /// How this server proves who you are: the words shown, and their symbol.
    func signIn(_ server: Server, _ client: Client) -> (text: String, icon: String) {
        if !server.headers.isEmpty { return ("API key", "key") }
        if server.url == nil { return server.env.isEmpty ? ("No key needed", "minus.circle") : ("API key", "key") }
        if ["Codex", "OpenCode", "Kilo"].contains(client.name) {
            switch client.name == "Codex" ? signIns[server.name] : listed[client.name + "/" + server.name] {
            case "o_auth": return ("Signed in with browser", "person.crop.circle.badge.checkmark")
            case "not_logged_in": return ("Not signed in", "person.crop.circle.badge.xmark")
            case "bearer_token": return ("API key", "key")
            default: break
            }
        }
        return ("No key saved", "person.crop.circle.badge.questionmark")
    }

    /// Runs the app's own sign-in command, which opens your browser.
    func connect(_ server: Server) {
        guard let client = group?.client, let tool = loginTool(client) else { return }
        let id = key(server), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        // OpenCode and Kilo may only print the sign-in page, so it is read and opened here
        let opensHere = client.name == "OpenCode" || client.name == "Kilo"
        let verb = opensHere ? "auth" : "login"
        // OpenCode skips servers saved in its old layout, so move them before signing in
        if client.name == "OpenCode" {
            do { try changeJSON(client) { _ in } }
            catch { message = "The sign-in could not start because the settings file of OpenCode could not be changed."; return }
        }
        process.arguments = [tool, "mcp", verb, server.name]
        process.environment = toolEnvironment()
        if let folder = client.project { process.currentDirectoryURL = URL(fileURLWithPath: folder) }
        // the input stays open, so a command that waits for the browser is not cut off
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if opensHere {
            process.currentDirectoryURL = URL(fileURLWithPath: client.project ?? NSHomeDirectory())
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            var text = ""
            var opened = false
            let home = server.url.flatMap { URL(string: $0)?.host }
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                if opened { return }   // keep reading so the command is never blocked
                text += String(decoding: data, as: UTF8.self)
                guard let url = signInLink(text) else { return }
                opened = true
                DispatchQueue.main.async {
                    self.links[id] = url
                    if url.host == home { NSWorkspace.shared.open(url) }
                }
            }
        }
        process.terminationHandler = { done in
            DispatchQueue.main.async {
                self.links[id] = nil
                guard self.connecting.removeValue(forKey: id) != nil else { return }   // cancelled
                self.message = done.terminationStatus == 0
                    ? "\(server.name) is now signed in for \(client.name). Restart it if the server does not show."
                    : "\(server.name) was not signed in. Finish the sign-in in your browser, or press Connect to try again."
                self.loadSignIns()
                self.loadListed()
                // the app connects a moment after the sign-in ends, so look again
                for wait in [3.0, 8.0] { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.loadListed() } }
            }
        }
        do { try process.run() } catch { message = "The sign-in could not start because the \(client.name) command was not found."; return }
        connecting[id] = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { if process.isRunning { process.terminate() } }
    }

    func cancelConnect(_ server: Server) {
        links[key(server)] = nil
        connecting.removeValue(forKey: key(server))?.terminate()
    }

    func copy(_ ask: CopyAsk) {
        do {
            let count = try add(ask.servers, to: ask.target)
            let extra = ask.servers.contains(where: \.needsInput)
                ? " One asks for a value with ${input:…}; edit it in the new app." : ""
            message = count == 0
                ? "Nothing was copied because \(ask.target.name) already has these servers or cannot use them."
                : "\(count) server(s) were added to \(ask.target.name). Restart it to use them. Online servers may ask you to sign in.\(extra)"
        } catch {
            message = "Nothing was copied to \(ask.target.name) because its settings file could not be read or written."
        }
        load()
    }

    func key(_ server: Server) -> String { (group?.client.name ?? "") + "/" + server.name }

    /// Testing a local server runs a program, so ask first.
    func askTest(_ server: Server) {
        if server.url == nil { testAsk = server } else { runTest(server) }
    }

    func runTest(_ server: Server) {
        let id = key(server)
        testing.insert(id)
        results[id] = nil
        DispatchQueue.global().async {
            let result = test(server)
            DispatchQueue.main.async { self.testing.remove(id); self.results[id] = result }
        }
    }

    /// Tests what is typed in the form, before it is saved.
    func testForm() {
        guard let server = readForm() else { return }
        formError = ""
        if server.url == nil && !formRunConfirmed { formTestAsk = server; return }
        formRunConfirmed = false
        formResult = nil
        testing.insert("form")
        DispatchQueue.global().async {
            let result = test(server)
            DispatchQueue.main.async { self.testing.remove("form"); self.formResult = result }
        }
    }

    func delete(_ server: Server) {
        guard let client = group?.client else { return }
        do {
            try remove(server.name, from: client)
            message = "\(server.name) was deleted from \(client.name). Restart it to apply this."
        } catch {
            message = "\(server.name) was not deleted because the settings file of \(client.name) could not be changed."
        }
        load()
    }

    func openForm(_ server: Server?) {
        guard let client = group?.client else { return }
        name = server?.name ?? ""
        online = server?.url != nil
        command = server?.command ?? ""
        arguments = server?.args.joined(separator: "\n") ?? ""
        address = server?.url ?? ""
        keys = ((server?.url == nil ? server?.env.map { "\($0.key)=\($0.value)" }
                 : server?.headers.map { "\($0.key): \($0.value)" }) ?? []).sorted().joined(separator: "\n")
        // "Authorization: Bearer …" has its own API key box
        let bearer = server?.url == nil ? nil : server?.headers["Authorization"].flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
        apiKey = bearer ?? ""
        showApiKey = false
        if bearer != nil { keys = keys.split(separator: "\n").filter { !$0.hasPrefix("Authorization:") }.joined(separator: "\n") }
        showKeys = keys.isEmpty
        formError = ""
        formResult = nil
        editing = Editing(client: client, original: server)
    }

    /// The server described by the form, or nil with the reason in formError.
    func readForm() -> Server? {
        guard let form = editing else { return nil }
        let clean = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        // an unchanged name is kept exactly; a new one is made safe for every app
        var server = Server(name: clean(name) == form.original?.name ? clean(name) : safeName(clean(name)))
        if clean(name).isEmpty { formError = "Enter a name for the server."; return nil }
        var pairs: [String: String] = [:]
        for line in keys.split(separator: "\n").map(String.init) where !clean(line).isEmpty {
            guard let cut = line.firstIndex(of: online ? ":" : "=") else {
                formError = online ? "Write each header as Name: value." : "Write each key as NAME=value."
                return nil
            }
            pairs[clean(String(line[..<cut]))] = clean(String(line[line.index(after: cut)...]))
        }
        if online {
            guard let url = URL(string: clean(address)), safeAddress(url), url.host != nil
            else { formError = "Enter a web address that starts with https://."; return nil }
            if !clean(apiKey).isEmpty { pairs["Authorization"] = "Bearer " + clean(apiKey) }
            server.url = clean(address)
            server.headers = pairs
        } else {
            if clean(command).isEmpty { formError = "Enter the command that starts the server, for example npx."; return nil }
            server.command = clean(command)
            server.args = arguments.split(separator: "\n").map { clean(String($0)) }.filter { !$0.isEmpty }
            server.env = pairs
        }
        return server
    }

    func submit() {
        guard let form = editing, let server = readForm() else { return }
        do {
            if form.original == nil {
                if let reason = blocker(server, form.client) {
                    formError = "\(server.name) was not added: \(reason)."
                    return
                }
                try add([server], to: form.client)
                message = "\(server.name) was added to \(form.client.name). Restart it to use the server."
            } else {
                let old = form.original?.name ?? server.name
                if old != server.name && group?.servers.contains(where: { $0.name == server.name }) == true {
                    formError = "\(form.client.name) already has a server called \(server.name)."
                    return
                }
                try rename(old, to: server.name, in: form.client)
                try update(server, in: form.client)
                message = old == server.name
                    ? "\(server.name) was saved in \(form.client.name). Restart it to apply the change."
                    : "\(old) is now called \(server.name). Restart \(form.client.name); if it used a browser sign-in, press Connect to sign in again."
                loadSignIns()
            }
            editing = nil
            load()
        } catch {
            formError = "The server was not saved because the settings file of \(form.client.name) could not be changed."
        }
    }
}

struct MCPView: View {
    @ObservedObject var model = MCPModel.shared

    func iconFace(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 14)).foregroundStyle(.secondary)
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color.secondary.opacity(0.1)))
            .contentShape(Circle())
    }

    func iconButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { iconFace(icon) }.buttonStyle(.plain).focusable(false).help(help)
    }

    /// The apps these servers can be copied to.
    @ViewBuilder func targetButtons(_ list: [Server], from: Client) -> some View {
        ForEach(model.targets.filter { $0.name != from.name }) { target in
            let usable = list.filter { blocker($0, target) == nil }
            let reason = list.count == 1 ? blocker(list[0], target) : nil
            Button(reason.map { "\(target.name) (\($0))" } ?? target.name) {
                model.ask = CopyAsk(servers: usable, target: target)
            }
            .disabled(usable.isEmpty)
        }
    }

    func resultText(_ result: (ok: Bool, message: String)) -> some View {
        // green works, blue is online but needs a key, orange is a real problem
        HStack(spacing: 5) {
            Circle().fill(result.ok ? Color.green : result.message == needsKey ? .blue : .orange).frame(width: 7, height: 7)
            Text(result.message).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A browser sign-in has no key to add, so say what "needs a key" really means for it.
    func shownResult(_ result: (ok: Bool, message: String)?, _ way: String) -> (ok: Bool, message: String)? {
        guard let result, result.message == needsKey else { return result }
        if way == "Signed in with browser" { return (true, "Online, and you are signed in.") }
        if way == "Not signed in" { return (false, "Online. Press Connect to sign in.") }
        return result
    }

    func row(_ server: Server, _ client: Client) -> some View {
        let id = model.key(server), way = model.signIn(server, client)
        let canConnect = server.url != nil && server.headers.isEmpty && loginTool(client) != nil
        let signedOut = way.text == "Not signed in"
        let dot: Color = signedOut ? .orange : way.text == "No key saved" ? .secondary.opacity(0.4) : .green
        return HStack(spacing: 14) {
            Text(server.name.split(separator: "/").last.map { String($0.prefix(1)).uppercased() } ?? "?")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.primary.opacity(0.06)))
            VStack(alignment: .leading, spacing: 4) {
                Text(server.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(dot).frame(width: 6, height: 6)
                    Text("\(server.disabled ? "Turned off  ·  " : "")\(way.text)  ·  \(server.url.flatMap { URL(string: $0)?.host } ?? (((server.command ?? "") as NSString).lastPathComponent + " on this Mac"))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let result = shownResult(model.results[id], way.text) {
                    HStack(spacing: 8) {
                        resultText(result)
                        if result.message == needsKey {
                            Button("Add key") { model.openForm(server) }.buttonStyle(.link).font(.caption)
                        }
                        Button { model.results[id] = nil } label: { Image(systemName: "xmark").font(.caption2) }
                            .buttonStyle(.plain).foregroundStyle(.tertiary).help("Close")
                    }
                }
            }
            Spacer()
            if model.connecting[id] != nil {
                ProgressView().controlSize(.small)
                if let url = model.links[id] {
                    // the host is named, so you can see where you are about to sign in
                    Button("Sign in at \(url.host ?? "unknown host")") { NSWorkspace.shared.open(url) }.buttonStyle(.link)
                }
                Button("Cancel") { model.cancelConnect(server) }.help("Finish the sign-in in your browser")
            } else if canConnect && (signedOut || (["OpenCode", "Kilo"].contains(client.name) && way.text == "No key saved")) {
                Button("Connect") { model.connect(server) }.buttonStyle(.borderedProminent)
            }
            if model.testing.contains(id) { ProgressView().controlSize(.small) }
            else { Button("Test") { model.askTest(server) }.buttonStyle(.link) }
            Menu {
                Button("Edit", systemImage: "pencil") { model.openForm(server) }
                Menu("Copy to") { targetButtons([server], from: client) }
                if canConnect && !signedOut {
                    Button(way.text == "No key saved" ? "Sign in with browser" : "Sign in again", systemImage: "person.crop.circle") { model.connect(server) }
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { model.deleteAsk = server }
            } label: { iconFace("ellipsis") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // apps with servers get a tab; the empty ones wait in a menu
            let used = model.groups.filter { !$0.servers.isEmpty || $0.client.name == model.group?.client.name }
            let empty = model.groups.filter { g in !used.contains { $0.client.name == g.client.name } }
            HStack(spacing: 8) {
                Picker("App", selection: Binding(
                    get: { model.group?.client.name ?? "" },
                    set: { model.selected = $0; model.message = "" })) {
                    ForEach(used, id: \.client.name) { g in
                        Text("\(g.client.name.replacingOccurrences(of: "Claude Code, project ", with: "Project "))  \(g.servers.count)")
                            .tag(g.client.name)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if !empty.isEmpty {
                    Menu {
                        ForEach(empty, id: \.client.name) { g in
                            Button(g.client.name) { model.selected = g.client.name; model.message = "" }
                        }
                    } label: { Label("Other apps", systemImage: "plus.circle") }
                    .fixedSize()
                }
            }
            if let group = model.group {
                let shown = group.servers.filter { model.search.isEmpty || $0.name.localizedCaseInsensitiveContains(model.search) }
                HStack(spacing: 10) {
                    TextField("Search", text: $model.search).textFieldStyle(.roundedBorder)
                    InfoButton(title: "What are MCP servers?", lines: [
                        (.blue, "MCP server", "A connection that lets an AI app use a tool or a service."),
                        (.green, "Copy to", "Adds it to another app. Nothing there is replaced."),
                        (.orange, "Keys", "Saved keys are copied too. They stay on this Mac."),
                        (.red, "Delete and edit", "The old settings file is kept with .macmonitor-backup at the end."),
                    ])
                    if group.client.canReceive && group.error.isEmpty {
                        Button { model.openForm(nil) } label: { Label("Add server", systemImage: "plus") }
                            .buttonStyle(.borderedProminent)
                    }
                    Menu {
                        if !group.servers.isEmpty {
                            Menu("Copy all to") { targetButtons(group.servers, from: group.client) }
                        }
                        Button("Read again", systemImage: "arrow.clockwise") { model.load(); model.loadSignIns() }
                    } label: { iconFace("ellipsis") }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }
                ScrollView {
                    VStack(spacing: 0) {
                        if !group.error.isEmpty { Text(group.error).foregroundStyle(.red) }
                        else if shown.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "point.3.connected.trianglepath.dotted").font(.largeTitle)
                                Text(model.search.isEmpty
                                     ? "\(group.client.name) has no MCP servers. Add one, or copy one from another app."
                                     : "No server name matches your search.")
                            }
                            .foregroundStyle(.secondary).padding(.top, 40).frame(maxWidth: .infinity)
                        }
                        ForEach(shown) { server in
                            row(server, group.client)
                            if server.name != shown.last?.name { Divider().padding(.leading, 66) }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(shown.isEmpty ? 0 : 0.05)))
                }
            }
            if !model.message.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
                    Text(model.message).frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
            }
        }
        .overlay { if model.groups.isEmpty { ProgressView("Reading your apps' settings…") } }
        .onAppear { model.load(); model.loadSignIns() }
        // coming back from the browser: sign-ins may have changed
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.loadListed()
            model.loadSignIns()
        }
        .sheet(item: $model.editing) { form($0) }
        .confirmationDialog("Run \(model.testAsk?.name ?? "this server") to test it?", isPresented: Binding(
            get: { model.testAsk != nil }, set: { if !$0 { model.testAsk = nil } }), presenting: model.testAsk) { server in
            Button("Run and test") { model.runTest(server) }
            Button("Cancel", role: .cancel) {}
        } message: { server in
            Text("This runs a program on your Mac with your access. Continue only if you trust it:\n\(server.commandLine)")
        }
        .confirmationDialog("Copy to \(model.ask?.target.name ?? "app")?", isPresented: Binding(
            get: { model.ask != nil }, set: { if !$0 { model.ask = nil } }), presenting: model.ask) { ask in
            Button("Copy") { model.copy(ask) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            let runs = ask.servers.filter { $0.url == nil }.map { "\(safeName($0.name)) runs: \($0.commandLine)" }
            Text("Adds \(ask.servers.map { safeName($0.name) }.joined(separator: ", ")) to ~/\(ask.target.file), with any saved keys. A backup of the file is kept."
                 + (runs.isEmpty ? "" : "\n\n\(ask.target.name) will run these programs:\n" + runs.joined(separator: "\n")))
        }
        .confirmationDialog("Delete \(model.deleteAsk?.name ?? "server")?", isPresented: Binding(
            get: { model.deleteAsk != nil }, set: { if !$0 { model.deleteAsk = nil } }), presenting: model.deleteAsk) { server in
            Button("Delete", role: .destructive) { model.delete(server) }
            Button("Cancel", role: .cancel) {}
        } message: { server in
            Text("This removes \(server.name) from \(model.group?.client.name ?? "this app") only. A backup of the settings file is kept.")
        }
    }

    func field(_ title: String, _ hint: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold())
            TextField(hint, text: text).textFieldStyle(.roundedBorder)
        }
    }

    func box(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold())
            TextEditor(text: text).font(.body.monospaced()).frame(height: 56)
                .autocorrectionDisabled().writingToolsBehavior(.disabled)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        }
    }

    func form(_ editing: Editing) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editing.original == nil ? "Add server to \(editing.client.name)" : "Edit \(editing.original?.name ?? "")")
                .font(.title2.bold())
            field("Name", "my-server", $model.name)
            if let old = editing.original?.name, old != model.name {
                Text("Renaming ends a browser sign-in for this server, so you sign in again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Type", selection: $model.online) {
                Text("Runs on this Mac").tag(false)
                Text("Online").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if model.online {
                field("Web address", "https://example.com/mcp", $model.address)
            } else {
                field("Command", "npx", $model.command)
                box("Arguments, one on each line", $model.arguments)
            }
            if model.online {
                VStack(alignment: .leading, spacing: 4) {
                    Text("API key").font(.subheadline.bold())
                    HStack(spacing: 8) {
                        Group {
                            if model.showApiKey { TextField("Paste your API key", text: $model.apiKey) }
                            else { SecureField("Paste your API key", text: $model.apiKey) }
                        }
                        .textFieldStyle(.roundedBorder)
                        iconButton(model.showApiKey ? "eye.slash" : "eye", "Show or hide the key") { model.showApiKey.toggle() }
                    }
                    if model.apiKey.isEmpty {
                        Text("No key is saved here. If you signed in with your browser, that sign-in stays inside the app and cannot be shown or copied.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if model.showKeys {
                box(model.online ? "Other headers, one Name: value on each line" : "Keys, one NAME=value on each line", $model.keys)
            } else {
                Button { model.showKeys = true } label: { Label("Show saved keys", systemImage: "eye") }
            }
            if !model.formError.isEmpty { Text(model.formError).foregroundStyle(.red) }
            if let result = model.formResult { resultText(result) }
            HStack {
                if model.testing.contains("form") {
                    ProgressView().controlSize(.small)
                    Text("Testing…").foregroundStyle(.secondary)
                } else {
                    Button { model.testForm() } label: { Label("Test", systemImage: "bolt") }
                }
                Spacer()
                Button("Cancel") { model.editing = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { model.submit() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 520)
        .confirmationDialog("Run this command to test it?", isPresented: Binding(
            get: { model.formTestAsk != nil }, set: { if !$0 { model.formTestAsk = nil } }), presenting: model.formTestAsk) { _ in
            Button("Run and test") { model.formRunConfirmed = true; model.testForm() }
            Button("Cancel", role: .cancel) {}
        } message: { server in
            Text("This runs a program on your Mac with your access:\n\(server.commandLine)")
        }
        // typed keys are not kept after the form closes
        .onDisappear { model.apiKey = ""; model.keys = "" }
    }
}
