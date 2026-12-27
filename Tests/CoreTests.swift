import Foundation
import Network

@main enum CoreTests {
    static func main() throws {
        mcpHome = CommandLine.arguments[1]
        openCodeCLI = mcpHome + "/opencode-cli"   // no version file yet, so the older layout
        let fm = FileManager.default
        func write(_ file: String, _ text: String) throws {
            let p = mcpHome + "/" + file
            try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: p, atomically: true, encoding: .utf8)
        }
        var failures = 0
        func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }

        try write(".claude.json", #"{"keep": 1, "mcpServers": {"io.x/local": {"command":"npx","args":["-y","pkg"],"env":{"KEY":"a\"b\\c"}}, "web": {"type":"http","url":"https://example.com/mcp","headers":{"Authorization":"Bearer t"}}}}"#)
        try write(".codex/config.toml", "model = \"m\"\n\n[mcp_servers.old]\ncommand = \"node\"\nargs = [\n  \"a.js\",\n  'b',\n]\n\n[mcp_servers.old.env]\nA = \"1\"\n\n[other]\ncommand = \"no\"\n")
        try write(".config/opencode/opencode.jsonc", "{\n // mine\n \"theme\": \"x//y\",\n}\n")

        func client(_ n: String, _ s: Style, _ f: String) -> Client { Client(name: n, style: s, file: f) }
        let claude = client("c", .claude, ".claude.json")
        let codex = client("x", .codex, ".codex/config.toml")
        let open = client("o", .opencode, ".config/opencode/opencode.jsonc")
        let desk = client("d", .desktop, "desk/config.json")
        let gem = client("g", .gemini, "gem/settings.json")
        let code = client("v", .vscode, "code/mcp.json")

        let from = try servers(of: claude)
        check(from.map(\.name) == ["io.x/local", "web"], "reads Claude servers")
        let old = try servers(of: codex)
        check(old.count == 1 && old[0].args == ["a.js", "b"] && old[0].env == ["A": "1"], "reads Codex multi-line args and env")

        for target in [codex, open, gem, code] {
            check(try add(from, to: target) == 2, "adds two to \(target.name)")
            let got = try servers(of: target).filter { $0.name == "local" || $0.name == "web" }
            check(got.count == 2 && got[0].command == "npx" && got[0].args == ["-y", "pkg"] && got[0].env["KEY"] == "a\"b\\c"
                  && got[1].url == "https://example.com/mcp" && got[1].headers["Authorization"] == "Bearer t",
                  "round trip is exact in \(target.name)")
            check(try add(from, to: target) == 0, "second copy adds nothing in \(target.name)")
        }
        check(try add(from, to: desk) == 1, "desktop takes only the local server")
        check(try servers(of: codex).contains { $0.name == "old" }, "Codex keeps its own server")
        check(try String(contentsOfFile: mcpHome + "/.codex/config.toml", encoding: .utf8).hasPrefix("model = \"m\""), "Codex file text kept")
        check(try readJSON(mcpHome + "/.config/opencode/opencode.jsonc")["theme"] as? String == "x//y", "other settings kept")
        check(fm.fileExists(atPath: mcpHome + "/.codex/config.toml.macmonitor-backup"), "backup made")

        // edit and delete
        try write("e/config.toml", "model = \"m\"\n\n[mcp_servers.a]\ncommand = \"node\"\nargs = [\n  \"[x]\",\n]\nstartup_timeout_sec = 5\n\n[mcp_servers.a.env]\nK = \"1\"\n\n[mcp_servers.a.tools.t]\napproval_mode = \"auto\"\n\n[mcp_servers.b]\nurl = \"https://b.example/mcp\"\n\n[other]\nz = 1\n")
        let e = client("e", .codex, "e/config.toml")
        var a = try servers(of: e)[0]
        a.command = "npx"; a.args = ["-y"]; a.env = ["K": "2"]
        try update(a, in: e)
        var text = try String(contentsOfFile: mcpHome + "/e/config.toml", encoding: .utf8)
        let after = try servers(of: e)
        check(after.count == 2 && after[0].command == "npx" && after[0].args == ["-y"] && after[0].env == ["K": "2"], "edit Codex server")
        check(text.contains("startup_timeout_sec = 5") && text.contains("approval_mode") && text.contains("[other]\nz = 1"), "edit keeps other settings")
        try remove("a", from: e)
        text = try String(contentsOfFile: mcpHome + "/e/config.toml", encoding: .utf8)
        check(try servers(of: e).map(\.name) == ["b"] && !text.contains("mcp_servers.a") && text.contains("model = \"m\"") && text.contains("[other]"), "delete Codex server only")

        try write("j/mcp.json", #"{"keep":2,"servers":{"a":{"type":"stdio","command":"x","args":[],"env":{"K":"1"},"gallery":"g"},"b":{"type":"sse","url":"https://b.example"}}}"#)
        let j = client("j", .vscode, "j/mcp.json")
        var ja = try servers(of: j)[0]
        ja.command = nil; ja.args = []; ja.env = [:]; ja.url = "https://a.example"
        try update(ja, in: j)
        let raw = (try readJSON(mcpHome + "/j/mcp.json")["servers"] as! [String: Any])["a"] as! [String: Any]
        check(raw["command"] == nil && raw["env"] == nil && raw["gallery"] as? String == "g" && raw["type"] as? String == "http", "edit local to online in JSON")
        try remove("a", from: j)
        check(try servers(of: j).map(\.name) == ["b"] && readJSON(mcpHome + "/j/mcp.json")["keep"] as? Int == 2, "delete JSON server only")

        try write("p/.claude.json", #"{"projects":{"/w":{"x":1,"mcpServers":{"f":{"command":"y"}}}}}"#)
        let proj = Client(name: "p", style: .claude, file: "p/.claude.json", project: "/w")
        try remove("f", from: proj)
        check(try servers(of: proj).isEmpty && ((readJSON(mcpHome + "/p/.claude.json")["projects"] as! [String: Any])["/w"] as! [String: Any])["x"] as? Int == 1, "delete from one project")

        // testing a local server, and listing tools
        var ok = Server(name: "ok"); ok.command = "/bin/sh"; ok.args = ["-c", "read x; echo '{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}'"]
        check(test(ok, wait: 5).ok, "working server passes")
        var quiet = Server(name: "q"); quiet.command = "/bin/sh"; quiet.args = ["-c", "exit 0"]
        check(!test(quiet, wait: 5).ok, "server that exits fails")
        var missing = Server(name: "m"); missing.command = "no-such-command-xyz"
        check(!test(missing, wait: 5).ok, "missing command fails")

        try write("cli/lib/node_modules/@a/b/run.js", "x")
        try write("cli/Cellar/thing/1.0/bin/thing", "x")
        try write("cli/bin/solo", "x")
        let base = mcpHome + "/cli"
        for f in ["lib/node_modules/@a/b/run.js", "Cellar/thing/1.0/bin/thing", "bin/solo"] {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base + "/" + f)
        }
        try fm.createSymbolicLink(atPath: base + "/bin/b", withDestinationPath: base + "/lib/node_modules/@a/b/run.js")
        try fm.createSymbolicLink(atPath: base + "/bin/thing", withDestinationPath: base + "/Cellar/thing/1.0/bin/thing")
        let tools = readCLITools(home: mcpHome, folders: [base + "/bin"])
        check(tools.map { "\($0.source.rawValue):\($0.name)" } == ["npm:@a/b", "Other:solo", "Brew:thing"], "CLI tools sorted by source")

        // rename
        try write("r/config.toml", "[mcp_servers.a]\nurl = \"https://a.example\"\n\n[mcp_servers.a.tools.t]\napproval_mode = \"auto\"\n\n[mcp_servers.b]\nurl = \"https://b.example\"\n")
        let r = client("r", .codex, "r/config.toml")
        try rename("a", to: "c", in: r)
        let rt = try String(contentsOfFile: mcpHome + "/r/config.toml", encoding: .utf8)
        check(try servers(of: r).map(\.name) == ["b", "c"] && rt.contains("[mcp_servers.c.tools.t]") && !rt.contains("mcp_servers.a"), "rename Codex server with its sub-tables")
        check((try? rename("c", to: "b", in: r)) == nil, "rename never replaces another server")
        try write("rj/mcp.json", #"{"servers":{"a":{"command":"x","gallery":"g"}}}"#)
        let rj = client("rj", .vscode, "rj/mcp.json")
        try rename("a", to: "z", in: rj)
        check((try readJSON(mcpHome + "/rj/mcp.json")["servers"] as! [String: Any]).keys.sorted() == ["z"], "rename JSON server")

        try write("bad/mcp.json", "{ broken")
        let bad = client("b", .claude, "bad/mcp.json")
        check((try? add(from, to: bad)) == nil, "broken file is refused")
        check(try String(contentsOfFile: mcpHome + "/bad/mcp.json", encoding: .utf8) == "{ broken", "broken file untouched")
        // Git: remote addresses lose user names and tokens, and repositories are read correctly
        check(cleanRemote("https://someone:secret@github.com/o/r.git").shown == "github.com/o/r", "token removed from remote")
        check(cleanRemote("git@github.com:o/r.git").web == "https://github.com/o/r", "ssh remote has a web page")
        check(cleanRemote("ssh://git@host.example.com:22/o/r").shown == "host.example.com/o/r", "ssh scheme cleaned")
        check(!cleanRemote("https://github.com/o/r?token=abc").shown.contains("abc"), "query removed")
        check(cleanRemote("/tmp/other").web.isEmpty, "local remote has no web page")
        let tree = mcpHome + "/tree"
        _ = gitOutput(["git", "init", "-q", "-b", "main", tree + "/app"])
        try "x".write(toFile: tree + "/app/new.txt", atomically: true, encoding: .utf8)
        _ = gitOutput(["git", "init", "-q", tree + "/Documents/hidden"])
        check(findRepos(in: tree, includePrivate: false) == [tree + "/app"], "private folders skipped")
        check(findRepos(in: tree, includePrivate: true).count == 2, "private folders included on request")
        let repo = readRepo(tree + "/app")
        check(repo.branch == "main" && repo.changes == 1 && !repo.published, "repository status read")
        // an online server that answers and then keeps the connection open must not make Test wait
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n\n"
                connection.send(content: Data(answer.utf8), completion: .idempotent)
            }
        }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
        var streaming = Server(name: "stream")
        streaming.url = "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/mcp"
        let began = Date()
        check(test(streaming).ok && -began.timeIntervalSinceNow < 5, "open connection does not delay the test")
        listener.cancel()
        // OpenCode 2 layout: old entries are moved into mcp.servers, nothing else is lost
        try write("opencode-cli.version", "2.6.6")
        try write("oc2/opencode.json", #"{"theme":"t","mcp":{"timeout":5,"Old":{"type":"remote","url":"https://example.com/a","enabled":true}}}"#)
        let new = Client(name: "OpenCode", style: .opencode, file: "oc2/opencode.json")
        var extra = Server(name: "New"); extra.url = "https://example.com/b"
        try add([extra], to: new)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: mcpHome + "/oc2/opencode.json"))) as! [String: Any]
        let mcp = saved["mcp"] as! [String: Any], nested = mcp["servers"] as! [String: [String: Any]]
        check(Set(nested.keys) == ["Old", "New"] && mcp["Old"] == nil && mcp["timeout"] != nil && saved["theme"] != nil, "OpenCode 2 layout written")
        check(nested.values.allSatisfy { $0["enabled"] == nil }, "OpenCode 2 has no enabled flag")
        check(try servers(of: new).map(\.name) == ["New", "Old"], "OpenCode 2 layout read")
        try remove("Old", from: new)
        check(try servers(of: new).map(\.name) == ["New"], "OpenCode 2 delete")
        // sign-in pages and statuses printed by OpenCode and Kilo
        check(signInLink("\u{1b}[90m  https://example.com/authorize?a=1&b=2\u{1b}[0m\n")?.query == "a=1&b=2", "sign-in page found")
        check(signInLink("  https://example.com/authorize?a=1") == nil, "half a line is not opened")
        check(signInLink("http://example.com/authorize?a=1\n") == nil, "only https is opened")
        check(signInLink("https://example.com/mcp\n") == nil, "a server address is not a sign-in page")
        let states = listedSignIns("● ⚠ A needs authentication\n● ✓ B connected\n● ✗ C failed\n", names: ["A", "B", "C"])
        check(states == ["A": "not_logged_in", "B": "o_auth"], "statuses read")
        // security: a turned-off server stays off, or is not copied
        try write("off/.claude.json", #"{"mcpServers":{"o":{"command":"x","disabled":true}}}"#)
        let off = try servers(of: client("off", .claude, "off/.claude.json"))
        check(off.first?.disabled == true, "turned-off server read")
        for (name, style, file) in [("x", Style.codex, "off/c.toml"), ("o", .opencode, "off/o.json")] {
            let target = client(name, style, file)
            try add(off, to: target)
            check(try servers(of: target).first?.disabled == true, "stays turned off in \(style)")
        }
        check(try add(off, to: client("g", .gemini, "off/g.json")) == 0, "not copied where it cannot stay off")
        var twin = Server(name: "a/same"); twin.command = "x"
        var twin2 = Server(name: "b/same"); twin2.command = "y"
        check(try add([twin, twin2], to: client("t", .vscode, "off/t.json")) == 1, "two names that match do not overwrite")
        var secretive = Server(name: "s"); secretive.command = "run"
        secretive.args = ["--api-key", "abc123", "--token=zzz", "plain"]; secretive.env = ["K": "hidden"]
        check(!["abc123", "zzz", "hidden"].contains(where: secretive.commandLine.contains) && secretive.commandLine.contains("plain"), "command shown without secrets")
        let mode = try fm.attributesOfItem(atPath: mcpHome + "/.codex/config.toml.macmonitor-backup")[.posixPermissions] as? Int
        check(mode == 0o600, "backup readable only by you")
        setenv("MONITOR_TEST_SECRET", "leak", 1)
        check(toolEnvironment()["MONITOR_TEST_SECRET"] == nil && toolEnvironment(["A": "1"])["A"] == "1", "only ordinary settings passed to programs")
        check(!safeAddress(URL(string: "http://example.com/mcp")!) && safeAddress(URL(string: "http://127.0.0.1/mcp")!), "plain http only to this Mac")
        check(helloAnswer("something \"result\" else") == nil && helloAnswer(#"{"jsonrpc":"2.0","id":9,"result":{}}"#) == nil, "only the answer to our question counts")
        // security: a repository cannot make the Git page run its program
        let trap = mcpHome + "/trap"
        _ = gitOutput(["git", "init", "-q", trap])
        try "a".write(toFile: trap + "/f", atomically: true, encoding: .utf8)
        try "f filter=x\n".write(toFile: trap + "/.gitattributes", atomically: true, encoding: .utf8)
        _ = gitOutput(["git", "-C", trap, "add", "."])
        _ = gitOutput(["git", "-C", trap, "config", "filter.x.clean", "touch '\(trap)/ran'; cat"])
        try "bb".write(toFile: trap + "/f", atomically: true, encoding: .utf8)
        check(readRepo(trap).unchecked && !fm.fileExists(atPath: trap + "/ran"), "repository with its own programs is not run")
        check(!canRunPrograms(tree + "/app"), "an ordinary repository is read")
        _ = gitOutput(["git", "-C", tree + "/app", "config", "something.new", "x"])
        check(canRunPrograms(tree + "/app"), "an unknown setting is not trusted")
        var long = Server(name: "l"); long.command = "run"; long.args = ["a1b2c3d4e5f6g7h8i9j0k1", "/Users/x/dir1/a-long-script-name.js"]
        check(!long.commandLine.contains("a1b2c3") && long.commandLine.contains("script-name"), "long keys hidden, paths shown")
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: mcpHome + "/.codex/config.toml")
        try save(Data("a = 1\n".utf8), to: mcpHome + "/.codex/config.toml")
        check(try fm.attributesOfItem(atPath: mcpHome + "/.codex/config.toml")[.posixPermissions] as? Int == 0o600, "written settings readable only by you")
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    }
}
