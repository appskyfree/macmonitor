import Foundation

/// One MCP server, in a shape every app's settings can be converted to and from.
struct Server: Identifiable {
    var name: String
    var command: String?
    var args: [String] = []
    var env: [String: String] = [:]
    var url: String?
    var headers: [String: String] = [:]
    var disabled = false             // turned off in the app it came from
    var id: String { name }

    /// Shown on screen. Arguments, keys and URL paths are left out because they can hold secrets.
    var summary: String {
        if let url { return "Online: " + (URL(string: url)?.host ?? "address saved") }
        return "Runs on this Mac: " + ((command ?? "?") as NSString).lastPathComponent
    }
    /// The whole command, with anything that looks like a secret hidden.
    var commandLine: String {
        var hide = false
        let words = args.map { word -> String in
            if hide { hide = false; return "•••" }
            let secret = word.range(of: "key|token|secret|password|authorization|bearer", options: [.regularExpression, .caseInsensitive]) != nil
            if secret && word.hasPrefix("-") && !word.contains("=") { hide = true; return word }
            // a long mix of letters and digits that is not a path or a package is treated as a key
            let random = word.count >= 20 && !word.contains("/") && !word.contains("@") && !word.hasPrefix("-")
                && word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
            if secret || random || word.hasPrefix("sk-") || word.contains("://") && (word.contains("@") || word.contains("?")) { return "•••" }
            return word
        }
        let names = env.keys.sorted().joined(separator: ", ")
        return ([command ?? "?"] + words).joined(separator: " ") + (names.isEmpty ? "" : "  (keys passed: \(names))")
    }
    var needsInput: Bool { (args + env.values + headers.values).contains { $0.contains("${input:") } }
}

/// Names every app accepts: "io.github.getsentry/sentry-mcp" becomes "sentry-mcp".
func safeName(_ name: String) -> String {
    let last = String(name.split(separator: "/").last ?? "server")
    return String(last.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "-" })
}

enum Style { case claude, desktop, codex, opencode, vscode, gemini }

struct Client: Identifiable {
    let name: String
    let style: Style
    let file: String
    var project: String? = nil       // Claude Code servers saved for one project folder
    var id: String { name }
    var canReceive: Bool { project == nil }
}

struct ClientError: Error { let message: String }

var mcpHome = NSHomeDirectory()

func clients() -> [Client] {
    let fm = FileManager.default
    func has(_ p: String) -> Bool { fm.fileExists(atPath: p.hasPrefix("/") ? p : mcpHome + "/" + p) }
    let support = "Library/Application Support/"
    var list: [(Bool, Client)] = [
        (has(".claude.json"), Client(name: "Claude Code", style: .claude, file: ".claude.json")),
        (has("/Applications/Claude.app"), Client(name: "Claude Desktop", style: .desktop, file: support + "Claude/claude_desktop_config.json")),
        (has(".codex"), Client(name: "Codex", style: .codex, file: ".codex/config.toml")),
        (has("/Applications/OpenCode.app") || has(".config/opencode"), Client(name: "OpenCode", style: .opencode,
            file: has(".config/opencode/opencode.jsonc") ? ".config/opencode/opencode.jsonc" : ".config/opencode/opencode.json")),
        (has("/Applications/Kilo.app") || has(".config/kilo"), Client(name: "Kilo", style: .opencode, file: ".config/kilo/kilo.jsonc")),
        (has(support + "Code - Insiders/User"), Client(name: "VS Code Insiders", style: .vscode, file: support + "Code - Insiders/User/mcp.json")),
        (has(support + "Code/User"), Client(name: "VS Code", style: .vscode, file: support + "Code/User/mcp.json")),
        (has(".cursor"), Client(name: "Cursor", style: .claude, file: ".cursor/mcp.json")),
        (has(".gemini"), Client(name: "Gemini CLI", style: .gemini, file: ".gemini/settings.json")),
    ]
    if let root = try? readJSON(mcpHome + "/.claude.json"), let projects = root["projects"] as? [String: Any] {
        for (path, value) in projects.sorted(by: { $0.key < $1.key })
        where !(((value as? [String: Any])?["mcpServers"] as? [String: Any])?.isEmpty ?? true) {
            list.append((true, Client(name: "Claude Code, project \((path as NSString).lastPathComponent)",
                                      style: .claude, file: ".claude.json", project: path)))
        }
    }
    return list.filter(\.0).map(\.1)
}

func hasComments(_ text: String) -> Bool { stripJSONC(text).hadComments }

/// Removes // and /* */ comments and trailing commas, leaving text inside quotes alone.
func stripJSONC(_ text: String) -> (json: String, hadComments: Bool) {
    let pattern = #"("(?:\\.|[^"\\])*")|(//[^\n]*|/\*[\s\S]*?\*/)|,(?=\s*(?://[^\n]*\n\s*)*[}\]])"#
    let regex = try! NSRegularExpression(pattern: pattern)
    let ns = text as NSString
    var out = "", at = 0, comments = false
    for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
        if m.range(at: 1).location != NSNotFound { out += ns.substring(with: m.range) }
        if m.range(at: 2).location != NSNotFound { comments = true }
        at = m.range.location + m.range.length
    }
    out += ns.substring(from: at)
    return (out, comments)
}

/// An absent or empty file is an empty settings object; an unreadable one is an error, never overwritten.
func readJSON(_ path: String) throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: path) else { return [:] }
    let text = try String(contentsOfFile: path, encoding: .utf8)
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
    guard let root = try JSONSerialization.jsonObject(with: Data(stripJSONC(text).json.utf8)) as? [String: Any]
    else { throw ClientError(message: "The settings file is not in the expected format.") }
    return root
}

var openCodeCLI = "/Applications/OpenCode.app/Contents/Resources/opencode-cli"
let kiloCLI = "/Applications/Kilo.app/Contents/Resources/kilo/darwin-arm64/bin/kilo"

/// OpenCode 2 and later keeps servers in mcp.servers and ignores the older layout.
func openCodeIsNew() -> Bool {
    let version = (try? String(contentsOfFile: openCodeCLI + ".version", encoding: .utf8)) ?? ""
    return (Int(version.split(separator: ".").first ?? "") ?? 0) >= 2
}

func jsonKey(_ style: Style) -> String {
    switch style {
    case .opencode: return "mcp"
    case .vscode: return "servers"
    default: return "mcpServers"
    }
}

func servers(of client: Client) throws -> [Server] {
    let path = mcpHome + "/" + client.file
    if client.style == .codex {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        return codexServers(try String(contentsOfFile: path, encoding: .utf8))
    }
    var root = try readJSON(path)
    if let project = client.project {
        root = ((root["projects"] as? [String: Any])?[project] as? [String: Any]) ?? [:]
    }
    var entries = root[jsonKey(client.style)] as? [String: Any] ?? [:]
    if client.style == .opencode, let nested = entries["servers"] as? [String: Any] {
        entries["servers"] = nil
        entries.merge(nested) { _, new in new }
    }
    return entries.compactMap { name, value -> Server? in
        guard let e = value as? [String: Any] else { return nil }
        var s = Server(name: name)
        if client.style == .opencode, let command = e["command"] as? [String] {
            s.command = command.first
            s.args = Array(command.dropFirst())
        } else {
            s.command = e["command"] as? String
            s.args = e["args"] as? [String] ?? []
        }
        s.env = (e["environment"] ?? e["env"]) as? [String: String] ?? [:]
        s.url = (e["url"] ?? e["httpUrl"]) as? String
        s.headers = e["headers"] as? [String: String] ?? [:]
        s.disabled = (e["enabled"] as? Bool) == false || (e["disabled"] as? Bool) == true
        return s.command == nil && s.url == nil ? nil : s
    }
    .sorted { $0.name < $1.name }
}

// MARK: Codex (TOML)

func tomlString(_ raw: String) -> String? {
    let v = raw.trimmingCharacters(in: .whitespaces)
    if v.hasPrefix("'"), let end = v.dropFirst().firstIndex(of: "'") { return String(v.dropFirst()[..<end]) }
    guard let r = v.range(of: #"^"(?:\\.|[^"\\])*""#, options: .regularExpression) else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(String(v[r]).utf8), options: .fragmentsAllowed) as? String
}

func matches(_ pattern: String, _ text: String) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern)
    let ns = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
        (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}

let quoted = #""(?:\\.|[^"\\])*"|'[^']*'"#

func codexServers(_ text: String) -> [Server] {
    var found: [String: Server] = [:]
    var name: String?, sub = "", pending = ""
    for line in text.components(separatedBy: .newlines) {
        let t = line.trimmingCharacters(in: .whitespaces)
        if pending.isEmpty && t.hasPrefix("[") {
            name = nil
            if let m = matches(#"^\[mcp_servers\.("[^"]*"|[A-Za-z0-9_-]+)(?:\.([A-Za-z_]+))?\]"#, t).first {
                name = m[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                sub = m[2]
                if found[name!] == nil { found[name!] = Server(name: name!) }
            }
            continue
        }
        guard let n = name, !t.hasPrefix("#") else { continue }
        pending += (pending.isEmpty ? "" : " ") + t
        // an array may run over several lines
        let bare = pending.replacingOccurrences(of: quoted, with: "", options: .regularExpression)
        if bare.filter({ $0 == "[" }).count > bare.filter({ $0 == "]" }).count { continue }
        let full = pending
        pending = ""
        guard let eq = full.firstIndex(of: "=") else { continue }
        let key = full[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        let value = String(full[full.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        if sub == "env" { found[n]?.env[key] = tomlString(value) }
        else if sub == "http_headers" { found[n]?.headers[key] = tomlString(value) }
        else if sub.isEmpty {
            switch key {
            case "command": found[n]?.command = tomlString(value)
            case "url": found[n]?.url = tomlString(value)
            case "enabled": found[n]?.disabled = value.hasPrefix("false")
            case "args": found[n]?.args = matches(quoted, value).compactMap { tomlString($0[0]) }
            case "env", "http_headers":
                for m in matches(#"([A-Za-z0-9_-]+|"[^"]*")\s*=\s*("# + quoted + ")", value) {
                    let k = m[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    if key == "env" { found[n]?.env[k] = tomlString(m[2]) } else { found[n]?.headers[k] = tomlString(m[2]) }
                }
            default: break
            }
        }
    }
    return found.values.filter { $0.command != nil || $0.url != nil }.sorted { $0.name < $1.name }
}

func tomlQuote(_ s: String) -> String {
    let data = try! JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
}

func codexBlock(_ s: Server, _ name: String) -> String {
    var lines = ["[mcp_servers.\(name)]"]
    if s.disabled { lines.append("enabled = false") }
    if let url = s.url { lines.append("url = \(tomlQuote(url))") }
    else {
        lines.append("command = \(tomlQuote(s.command ?? ""))")
        lines.append("args = [\(s.args.map(tomlQuote).joined(separator: ", "))]")
    }
    for (table, values) in [("env", s.env), ("http_headers", s.headers)] where !values.isEmpty {
        lines.append("\n[mcp_servers.\(name).\(table)]")
        lines += values.sorted { $0.key < $1.key }.map { "\(tomlQuote($0.key)) = \(tomlQuote($0.value))" }
    }
    return lines.joined(separator: "\n") + "\n"
}

// MARK: Copying

/// Why this server cannot go to this app, or nil when it can.
func blocker(_ s: Server, _ target: Client) -> String? {
    if target.style == .desktop && s.url != nil { return "online servers are added in its Connectors screen" }
    if s.disabled && ![Style.codex, .opencode].contains(target.style) {
        return "it is turned off and this app cannot keep it off"
    }
    if let existing = try? servers(of: target), existing.contains(where: { safeName($0.name) == safeName(s.name) }) {
        return "already there"
    }
    return nil
}

func entry(_ s: Server, _ style: Style) -> [String: Any] {
    var e: [String: Any] = [:]
    if let url = s.url {
        switch style {
        case .gemini: e["httpUrl"] = url
        case .opencode: e = ["type": "remote", "url": url, "enabled": true]
        default: e = ["type": "http", "url": url]
        }
        if !s.headers.isEmpty { e["headers"] = s.headers }
    } else if style == .opencode {
        e = ["type": "local", "command": [s.command ?? ""] + s.args, "enabled": true]
        if !s.env.isEmpty { e["environment"] = s.env }
    } else {
        e = ["command": s.command ?? "", "args": s.args]
        if style == .claude || style == .vscode { e["type"] = "stdio" }
        if !s.env.isEmpty { e["env"] = s.env }
    }
    if s.disabled && style == .opencode { e["enabled"] = false }
    return e
}

/// Writes settings, keeping the old file as a backup and its permissions.
func save(_ data: Data, to path: String) throws {
    let fm = FileManager.default
    let exists = fm.fileExists(atPath: path)
    // a settings file can hold keys, so after a change only you can read it
    let mode = ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? Int ?? 0o600) & 0o700
    try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    if exists {
        let backup = path + ".macmonitor-backup"
        try? fm.removeItem(atPath: backup)
        try fm.copyItem(atPath: path, toPath: backup)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup)
    }
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
}

/// Changes the server list of a JSON settings file, for the whole app or one Claude Code project.
func changeJSON(_ client: Client, _ change: (inout [String: Any]) throws -> Void) throws {
    let path = mcpHome + "/" + client.file
    var root = try readJSON(path)
    let key = jsonKey(client.style)
    func apply(_ holder: inout [String: Any]) throws {
        if let old = holder[key], !(old is [String: Any]) { throw ClientError(message: "The settings file is not in the expected format.") }
        var entries = holder[key] as? [String: Any] ?? [:]
        if client.name == "OpenCode" && (entries["servers"] is [String: Any] || openCodeIsNew()) {
            var nested = entries["servers"] as? [String: Any] ?? [:]
            // move servers saved in the old layout; other settings stay where they are
            for (name, value) in entries where name != "servers" {
                guard var old = value as? [String: Any], old["type"] != nil || old["command"] != nil || old["url"] != nil else { continue }
                old["disabled"] = (old["enabled"] as? Bool) == false ? true : nil
                old["enabled"] = nil
                if nested[name] == nil { nested[name] = old }
                entries[name] = nil
            }
            try change(&nested)
            for (name, value) in nested {
                if var e = value as? [String: Any], let on = e["enabled"] as? Bool {
                    if !on { e["disabled"] = true }
                    e["enabled"] = nil
                    nested[name] = e
                }
            }
            entries["servers"] = nested
        } else {
            try change(&entries)
        }
        holder[key] = entries
    }
    if let project = client.project {
        guard var projects = root["projects"] as? [String: Any], var holder = projects[project] as? [String: Any]
        else { throw ClientError(message: "The project is no longer in the settings file.") }
        try apply(&holder)
        projects[project] = holder
        root["projects"] = projects
    } else {
        try apply(&root)
    }
    try save(JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), to: path)
}

/// Splits a Codex file into the lines of one server and all the other lines.
/// Each of the server's lines comes with the name of its sub-table ("" for the main one).
func splitCodex(_ text: String, _ name: String) -> (before: [String], own: [(sub: String, lines: [String])], after: [String]) {
    var before: [String] = [], after: [String] = [], own: [(sub: String, lines: [String])] = []
    var inside = false, found = false
    for line in text.components(separatedBy: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        // a table header, not a line of a multi-line array
        if let m = matches(#"^\[\[?\s*("[^"]*"|[A-Za-z0-9_.-]+)(.*)\]\]?\s*(#.*)?$"#, t).first {
            let header = String(t.dropFirst().prefix(while: { $0 != "]" }))
            let pattern = #"^mcp_servers\.("[^"]*"|[A-Za-z0-9_-]+)(?:\.(.+))?$"#
            let part = matches(pattern, header).first
            inside = part?[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) == name
            if inside { found = true; own.append((part?[2] ?? "", [line])); continue }
            _ = m
        }
        if inside { own[own.count - 1].lines.append(line) }
        else if found { after.append(line) }
        else { before.append(line) }
    }
    return (before, own, after)
}

func joinCodex(_ parts: [String]) -> Data {
    var text = parts.joined(separator: "\n")
    while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
    text = text.trimmingCharacters(in: .newlines)
    return Data((text.isEmpty ? "" : text + "\n").utf8)
}

func remove(_ name: String, from client: Client) throws {
    if client.style == .codex {
        let path = mcpHome + "/" + client.file
        let split = splitCodex(try String(contentsOfFile: path, encoding: .utf8), name)
        if split.own.isEmpty { throw ClientError(message: "The server is no longer in the file.") }
        try save(joinCodex(split.before + split.after), to: path)
    } else {
        try changeJSON(client) { entries in
            if entries.removeValue(forKey: name) == nil { throw ClientError(message: "The server is no longer in the file.") }
        }
    }
}

/// Gives a server a new name, keeping all its settings. Another server is never replaced.
func rename(_ old: String, to new: String, in client: Client) throws {
    if old == new { return }
    if try servers(of: client).contains(where: { $0.name == new }) { throw ClientError(message: "A server with this name already exists.") }
    if client.style == .codex {
        let path = mcpHome + "/" + client.file
        let split = splitCodex(try String(contentsOfFile: path, encoding: .utf8), old)
        if split.own.isEmpty { throw ClientError(message: "The server is no longer in the file.") }
        var lines = split.before
        for part in split.own {
            var block = part.lines
            block[0] = "[mcp_servers." + new + (part.sub.isEmpty ? "" : "." + part.sub) + "]"
            lines += block
        }
        try save(joinCodex(lines + split.after), to: path)
    } else {
        try changeJSON(client) { entries in
            guard let value = entries.removeValue(forKey: old) else { throw ClientError(message: "The server is no longer in the file.") }
            entries[new] = value
        }
    }
}

/// Saves new details for an existing server. Settings the form does not show are kept.
func update(_ s: Server, in client: Client) throws {
    if client.style == .codex {
        let path = mcpHome + "/" + client.file
        let split = splitCodex(try String(contentsOfFile: path, encoding: .utf8), s.name)
        guard let main = split.own.first(where: { $0.sub.isEmpty }) else { throw ClientError(message: "The server is no longer in the file.") }
        // keep the other keys of the main table, dropping the ones written again below
        var kept: [String] = [], skipping = false, depth = 0
        for line in main.lines.dropFirst() {
            let bare = line.replacingOccurrences(of: quoted, with: "", options: .regularExpression)
            if depth == 0 { skipping = !matches(#"^\s*(command|args|url|env|http_headers)\s*="#, line).isEmpty }
            depth += bare.filter({ $0 == "[" }).count - bare.filter({ $0 == "]" }).count
            if !skipping && !line.trimmingCharacters(in: .whitespaces).isEmpty { kept.append(line) }
        }
        let header = main.lines[0]
        let nameInFile = matches(#"^\s*\[mcp_servers\.("[^"]*"|[A-Za-z0-9_-]+)\]"#, header).first?[1] ?? s.name
        var again = s
        again.disabled = false               // an "enabled" line is among the kept ones
        var block = codexBlock(again, nameInFile).components(separatedBy: "\n")
        let firstSub = block.firstIndex(where: \.isEmpty) ?? block.count
        block.insert(contentsOf: kept, at: firstSub)
        for part in split.own where !["", "env", "http_headers"].contains(part.sub) { block += part.lines }
        try save(joinCodex(split.before + block + [""] + split.after), to: path)
    } else {
        try changeJSON(client) { entries in
            guard var old = entries[s.name] as? [String: Any] else { throw ClientError(message: "The server is no longer in the file.") }
            var kept = s
            kept.disabled = false            // the file's own on or off setting stays as it is
            var new = entry(kept, client.style)
            if old["enabled"] != nil { new["enabled"] = old["enabled"] }
            for key in ["command", "args", "env", "environment", "url", "httpUrl", "headers", "type"] where new[key] == nil {
                old[key] = nil
            }
            // an online server keeps its own kind ("sse" or "http") when it stays online
            if s.url != nil, let kind = (entries[s.name] as? [String: Any])?["type"] as? String, ["sse", "http"].contains(kind) {
                new["type"] = kind
            }
            entries[s.name] = old.merging(new) { _, fresh in fresh }
        }
    }
}

/// Adds servers to an app's settings. Existing entries are never replaced.
/// Returns how many were added.
@discardableResult
func add(_ list: [Server], to target: Client) throws -> Int {
    let path = mcpHome + "/" + target.file
    var taken = Set<String>()
    let fresh = list.filter { blocker($0, target) == nil && taken.insert(safeName($0.name)).inserted }
    if fresh.isEmpty { return 0 }
    if target.style == .codex {
        var text = FileManager.default.fileExists(atPath: path) ? try String(contentsOfFile: path, encoding: .utf8) : ""
        for s in fresh {
            if !text.isEmpty { text += text.hasSuffix("\n") ? "\n" : "\n\n" }
            text += codexBlock(s, safeName(s.name))
        }
        try save(Data(text.utf8), to: path)
    } else {
        try changeJSON(target) { entries in
            for s in fresh { entries[safeName(s.name)] = entry(s, target.style) }
        }
    }
    return fresh.count
}

// MARK: Testing a server

/// An app opened from Finder has a short PATH, so add the usual places for developer tools.
func toolEnvironment(_ extra: [String: String] = [:]) -> [String: String] {
    // Only ordinary settings are passed on, never whatever keys happen to be in this app's environment.
    let passed: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "PATH",
                               "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy"]
    var env = ProcessInfo.processInfo.environment.filter { passed.contains($0.key) }
    let home = NSHomeDirectory()
    env["PATH"] = (["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.bun/bin"]
                   + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
    return env.merging(extra) { _, new in new }
}

let needsKey = "Online. Add an API key to test it fully."

/// Keys never travel unprotected: only https, or http to this Mac itself.
func safeAddress(_ url: URL) -> Bool {
    url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url.host ?? ""))
}

let replyLimit = 1_000_000

/// Finds the answer to our own request: true for a proper result, false for an error, nil if not there yet.
/// Accepts plain JSON, one object per line, and "data:" lines of an event stream.
func helloAnswer(_ text: String) -> Bool? {
    for line in [text] + text.components(separatedBy: .newlines) {
        var body = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("data:") { body = String(body.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              o["jsonrpc"] as? String == "2.0", o["id"] as? Int == 1 else { continue }
        if o["result"] is [String: Any] { return true }
        if o["error"] != nil { return false }
    }
    return nil
}

/// When a process started, to tell it apart from a later one that got the same number. 0 when it has ended.
func startTime(_ pid: Int32) -> Int {
    var info = kinfo_proc()
    var length = MemoryLayout<kinfo_proc>.stride
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &length, nil, 0) == 0, length > 0 else { return 0 }
    return Int(info.kp_proc.p_starttime.tv_sec) * 1_000_000 + Int(info.kp_proc.p_starttime.tv_usec)
}

/// Ends a program and whatever it started.
func stopTree(_ process: Process) {
    guard process.isRunning else { return }
    func children(_ pid: Int32) -> [Int32] {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(pid)]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return [] }
        let found = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return found.split(separator: "\n").compactMap { Int32($0) }.flatMap { children($0) + [$0] }
    }
    let below = children(process.processIdentifier).map { (pid: $0, started: startTime($0)) }
    for child in below { kill(child.pid, SIGTERM) }
    process.terminate()
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
        // only the very same processes: a number can be given to a new one in the meantime
        for child in below where child.started != 0 && startTime(child.pid) == child.started { kill(child.pid, SIGKILL) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"mac-monitor","version":"1.0"}}}"#

/// Collects an online server's answer and stops as soon as it has arrived.
/// Some servers keep the connection open afterwards, so waiting for the end would look like a freeze.
final class ReplyReader: NSObject, URLSessionDataDelegate {
    let done = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var code = 0
    var text = ""
    var failed = false
    private var body = Data()

    /// A redirect to another host would carry the saved key with it, so it is not followed.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let from = task.originalRequest?.url, to = request.url
        let same = from?.host == to?.host && from?.port == to?.port && to.map(safeAddress) == true
        completionHandler(same ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.lock(); code = status; lock.unlock()
        completionHandler(.allow)
        if !(200..<300).contains(status) { done.signal() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); defer { lock.unlock() }
        if body.count < replyLimit { body.append(data) }
        text = String(decoding: body, as: UTF8.self)
        if helloAnswer(text) != nil || body.count >= replyLimit { done.signal() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); failed = error != nil; lock.unlock()
        done.signal()
    }
}

/// Asks the server to start a session, the same first step an AI app takes. The reply text never includes keys.
/// Blocks while waiting, so call it away from the main thread.
func test(_ s: Server, wait: TimeInterval = 40) -> (ok: Bool, message: String) {
    if s.needsInput { return (false, "Not tested: it still has a ${input:…} value. Edit it and enter the real value.") }
    let done = DispatchSemaphore(value: 0)
    if let address = s.url {
        guard let url = URL(string: address) else { return (false, "The web address is not valid.") }
        guard safeAddress(url) else {
            return (false, "Not tested: the address does not start with https://, so your key could be read on the way.")
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = Data(hello.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in s.headers { request.setValue(v, forHTTPHeaderField: k) }
        let reply = ReplyReader()
        let session = URLSession(configuration: .ephemeral, delegate: reply, delegateQueue: nil)
        session.dataTask(with: request).resume()
        _ = reply.done.wait(timeout: .now() + 16)
        session.invalidateAndCancel()
        reply.lock.lock(); defer { reply.lock.unlock() }
        if helloAnswer(reply.text) == true && (200..<300).contains(reply.code) { return (true, "Works. The server answered.") }
        switch reply.code {
        case 401, 403:
            return (false, s.headers.isEmpty
                ? needsKey
                : "The server refused the saved key (code \(reply.code)). Edit it and check the key.")
        case 404: return (false, "Nothing was found at this address (code 404). Check the web address.")
        case 0:
            return (false, reply.failed ? "The server could not be reached. Check the address and your internet."
                                        : "No answer within 15 seconds. Check the address and your internet.")
        default: return (false, "The server answered with code \(reply.code), not an MCP reply. Check the address.")
        }
    }
    signal(SIGPIPE, SIG_IGN)
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [s.command ?? ""] + s.args
    process.environment = toolEnvironment(s.env)
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    var text = Data()
    let lock = NSLock()
    output.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty { handle.readabilityHandler = nil; done.signal(); return }
        lock.lock(); defer { lock.unlock() }
        if text.count < replyLimit { text.append(data) }
        if text.count >= replyLimit || helloAnswer(String(decoding: text, as: UTF8.self)) != nil { done.signal() }
    }
    do { try process.run() } catch { return (false, "The command could not be started. Check that it is installed.") }
    try? input.fileHandleForWriting.write(contentsOf: Data((hello + "\n").utf8))
    let timedOut = done.wait(timeout: .now() + wait) == .timedOut
    output.fileHandleForReading.readabilityHandler = nil
    lock.lock(); let reply = String(decoding: text, as: UTF8.self); lock.unlock()
    try? input.fileHandleForWriting.close()
    stopTree(process)
    let answer = helloAnswer(reply)
    if answer == true { return (true, "Works. The server started and answered.") }
    if answer == false { return (false, "The server started but replied with an error. Check its keys.") }
    if timedOut { return (false, "The command ran but did not answer in \(Int(wait)) seconds.") }
    return (false, "The command stopped without answering. Check the command, its arguments and keys.")
}

// MARK: Signing in

/// Apps whose command line can run a browser sign-in for a saved server.
func loginTool(_ client: Client) -> String? {
    switch client.name {
    case "Codex": return "codex"
    case "Claude Code": return "claude"
    case "OpenCode": return FileManager.default.isExecutableFile(atPath: openCodeCLI) ? openCodeCLI : "opencode"
    case "Kilo": return FileManager.default.isExecutableFile(atPath: kiloCLI) ? kiloCLI : "kilo"
    default: return client.project == nil ? nil : "claude"
    }
}

/// Command output without the codes that colour it in Terminal.
func plainText(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{1b}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
}

/// The sign-in page a command printed, once its whole line has arrived. Only https pages are opened.
func signInLink(_ output: String) -> URL? {
    let text = plainText(output)
    guard let found = text.range(of: #"https://[^\s"'<>]+\?[^\s"'<>]+(?=\s)"#, options: .regularExpression) else { return nil }
    return URL(string: String(text[found]))
}

/// Reads the status that `mcp list` shows for each of the given servers.
func listedSignIns(_ output: String, names: [String]) -> [String: String] {
    var found: [String: String] = [:]
    for line in plainText(output).components(separatedBy: "\n") {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        for name in names where words.contains(name) {
            let low = line.lowercased()
            if low.contains("needs auth") || low.contains("needs_auth") { found[name] = "not_logged_in" }
            else if low.contains("connected") && !low.contains("not connected") && !low.contains("disconnected") { found[name] = "o_auth" }
        }
    }
    return found
}

/// OpenCode and Kilo report sign-ins in their own list. Blocks, so call it away from the screen thread.
func toolSignIns(_ tool: String, names: [String]) -> [String: String] {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [tool, "mcp", "list"]
    process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
    process.environment = toolEnvironment()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return [:] }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    return listedSignIns(String(decoding: data, as: UTF8.self), names: names)
}

/// What Codex itself says about each server's sign-in. Other apps do not report it.
func codexSignIns() -> [String: String] {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["codex", "mcp", "list", "--json"]
    process.environment = toolEnvironment()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return [:] }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    return Dictionary(list.compactMap { item -> (String, String)? in
        guard let name = item["name"] as? String, let status = item["auth_status"] as? String else { return nil }
        return (name, status)
    }, uniquingKeysWith: { first, _ in first })
}
