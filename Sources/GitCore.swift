import Foundation

struct Repo: Identifiable {
    let path: String
    let branch: String
    let remote: String      // without any user name or token
    let web: String         // empty when there is no page to open
    var unchecked = false   // its own settings could run programs, so its status was not read
    let changes: Int
    let ahead: Int
    let behind: Int
    let published: Bool     // the branch has a copy on the server to compare with
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

struct GitAccount: Identifiable, Hashable {
    let kind: String
    let name: String
    let detail: String
    var id: String { kind + name + detail }
}

/// Folders macOS asks permission for. They are searched only when you ask.
let gitPrivateFolders: Set<String> = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]

func findRepos(in home: String, includePrivate: Bool, depth: Int = 5) -> [String] {
    let fm = FileManager.default
    var found: [String] = []
    let skip: Set<String> = ["Library", "Applications", "node_modules", "vendor", "build", "dist"]
    func walk(_ dir: String, _ level: Int) {
        if fm.fileExists(atPath: dir + "/.git") { found.append(dir) }
        guard level < depth, let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for name in names where !name.hasPrefix(".") && !skip.contains(name) {
            if level == 0 && !includePrivate && gitPrivateFolders.contains(name) { continue }
            let child = dir + "/" + name
            // links are not followed, so a folder is never searched twice
            if (try? fm.attributesOfItem(atPath: child)[.type] as? FileAttributeType) == .typeDirectory { walk(child, level + 1) }
        }
    }
    walk(home, 0)
    return found
}

/// A remote address without the user name or token it may carry, and the web page for it.
func cleanRemote(_ raw: String) -> (shown: String, web: String) {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty || text.hasPrefix("/") || text.hasPrefix(".") || text.hasPrefix("file:") { return (text, "") }
    if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
    else if let colon = text.firstIndex(of: ":") { text.replaceSubrange(colon...colon, with: "/") }   // git@host:owner/repo
    var parts = text.split(separator: "/", maxSplits: 1).map(String.init)
    if parts.isEmpty { return ("", "") }
    if let at = parts[0].lastIndex(of: "@") { parts[0] = String(parts[0][parts[0].index(after: at)...]) }
    parts[0] = String(parts[0].split(separator: ":").first ?? "")
    if parts.count > 1 {
        parts[1] = String(parts[1].split(whereSeparator: { $0 == "?" || $0 == "#" }).first ?? "")
        if parts[1].hasSuffix(".git") { parts[1] = String(parts[1].dropLast(4)) }
    }
    let shown = parts.joined(separator: "/")
    return (shown, parts[0].contains(".") ? "https://" + shown : "")
}

/// Runs a command and returns what it printed, or nothing when it failed.
func gitOutput(_ arguments: [String], both: Bool = false) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = arguments
    p.environment = toolEnvironment(["LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0"])
    let out = Pipe()
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = out
    p.standardError = both ? out : FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Settings known to be harmless when reading a repository. Hooks and fsmonitor are switched off on the command line.
private let harmlessSettings = "^(core\\.(repositoryformatversion|filemode|bare|logallrefupdates|ignorecase|precomposeunicode"
    + "|symlinks|autocrlf|eol|safecrlf|quotepath|longpaths|fsmonitor|hookspath|untrackedcache)"
    + "|remote\\..+\\.(url|pushurl|fetch|push|prune|tagopt|mirror|gh-resolved)"
    + "|branch\\..+|submodule\\..+|(user|pull|push|fetch|init|gc|gui|lfs|advice|color)\\..+"
    + "|merge\\.(ff|conflictstyle))$"

/// A copied or unpacked folder can carry settings that make Git start a program. Anything not known
/// to be harmless counts, and so does a repository whose settings cannot be read.
func canRunPrograms(_ path: String) -> Bool {
    let keys = gitOutput(["git", "-C", path, "config", "--local", "--no-includes", "--name-only", "--list"])
        .lowercased().split(separator: "\n")
    return keys.isEmpty || keys.contains { $0.range(of: harmlessSettings, options: .regularExpression) == nil }
}

/// Only reads. A repository whose settings could run a program is listed but not looked into.
func readRepo(_ path: String) -> Repo {
    let base = ["git", "-C", path, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "--no-optional-locks"]
    let risky = canRunPrograms(path)
    var branch = "", changes = 0, ahead = 0, behind = 0, published = false
    // submodules have settings of their own, so they are not entered
    let status = risky ? "" : gitOutput(base + ["status", "--porcelain=v2", "--branch", "--ignore-submodules=all"])
    for line in status.split(separator: "\n") {
        let words = line.split(separator: " ")
        if line.hasPrefix("# branch.head "), words.count > 2 { branch = String(words[2]) }
        else if line.hasPrefix("# branch.ab "), words.count > 3 {
            published = true
            ahead = abs(Int(words[2]) ?? 0)
            behind = abs(Int(words[3]) ?? 0)
        } else if !line.hasPrefix("#") { changes += 1 }
    }
    let remote = cleanRemote(gitOutput(base + ["config", "--get", "remote.origin.url"]))
    return Repo(path: path, branch: risky ? "not checked for safety" : branch == "(detached)" ? "no branch" : branch,
                remote: remote.shown, web: remote.web, unchecked: risky,
                changes: changes, ahead: ahead, behind: behind, published: published)
}

/// Account names only. No password or token is ever asked for.
func readGitAccounts(home: String = NSHomeDirectory()) -> [GitAccount] {
    var list: [GitAccount] = []
    let name = gitOutput(["git", "config", "--global", "user.name"]).trimmingCharacters(in: .whitespacesAndNewlines)
    let email = gitOutput(["git", "config", "--global", "user.email"]).trimmingCharacters(in: .whitespacesAndNewlines)
    if !name.isEmpty || !email.isEmpty {
        list.append(GitAccount(kind: "Commit name", name: name.isEmpty ? email : name, detail: name.isEmpty ? "" : email))
    }
    for line in gitOutput(["gh", "auth", "status"], both: true).split(separator: "\n") {
        guard let at = line.range(of: "Logged in to ") else { continue }
        let words = line[at.upperBound...].split(separator: " ")
        if words.count > 2 { list.append(GitAccount(kind: "GitHub CLI", name: String(words[2]), detail: String(words[0]))) }
    }
    for host in ["github.com", "gitlab.com", "bitbucket.org"] {
        for line in gitOutput(["security", "find-internet-password", "-s", host]).split(separator: "\n") where line.contains("\"acct\"<blob>=\"") {
            let value = line.components(separatedBy: "<blob>=\"").last?.dropLast() ?? ""
            if !value.isEmpty { list.append(GitAccount(kind: "Saved in Keychain", name: String(value), detail: host)) }
        }
    }
    let ssh = home + "/.ssh"
    for file in ((try? FileManager.default.contentsOfDirectory(atPath: ssh)) ?? []).sorted() where file.hasSuffix(".pub") {
        let words = ((try? String(contentsOfFile: ssh + "/" + file, encoding: .utf8)) ?? "").split(separator: " ")
        let note = words.count > 2 ? words.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines) : ""
        list.append(GitAccount(kind: "SSH key", name: (file as NSString).deletingPathExtension, detail: note))
    }
    return list
}
