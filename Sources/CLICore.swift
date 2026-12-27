import Foundation

struct CLITool: Identifiable {
    enum Source: String { case npm = "npm", brew = "Brew", other = "Other" }
    let name: String
    let source: Source
    var commands: [String]
    let paths: [String]          // the files or links typed in Terminal
    var npmRoot: String? = nil   // folder that holds lib/node_modules
    var id: String { source.rawValue + "/" + name + "/" + (paths.first ?? "") }
}

/// Tools this Mac's own work depends on; the app will not remove them.
let keptTools: Set<String> = ["npm", "corepack", "node", "git", "gh", "claude", "codex", "brew", "@openai/codex", "@anthropic-ai/claude-code"]

/// Every command in the folders where installers put them. macOS's own tools are left out.
func readCLITools(home: String = NSHomeDirectory(), folders: [String]? = nil) -> [CLITool] {
    let fm = FileManager.default
    let places = folders ?? ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.npm-global/bin",
                             home + "/.bun/bin", home + "/.cargo/bin", home + "/go/bin", home + "/.deno/bin", home + "/.opencode/bin"]
    var found: [String: CLITool] = [:]
    for folder in places {
        for command in ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).sorted() where !command.hasPrefix(".") {
            let path = folder + "/" + command
            var isFolder: ObjCBool = false
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard fm.fileExists(atPath: target, isDirectory: &isFolder), !isFolder.boolValue,
                  fm.isExecutableFile(atPath: target) else { continue }
            var name = command, source = CLITool.Source.other, npmRoot: String? = nil
            if let cut = target.range(of: "/lib/node_modules/") {
                let parts = target[cut.upperBound...].split(separator: "/").map(String.init)
                name = parts.first?.hasPrefix("@") == true && parts.count > 1 ? parts[0] + "/" + parts[1] : parts.first ?? command
                source = .npm
                npmRoot = String(target[..<cut.lowerBound])
                // a tool Homebrew installed with npm inside its own folder belongs to Brew
                if target.contains("/Cellar/") { source = .brew; npmRoot = nil }
            }
            if let cut = target.range(of: "/Cellar/") {
                name = String(target[cut.upperBound...].prefix(while: { $0 != "/" }))
                source = .brew
            }
            let key = source.rawValue + "/" + name
            if var tool = found[key] {
                if !tool.commands.contains(command) { tool.commands.append(command) }
                found[key] = CLITool(name: name, source: source, commands: tool.commands, paths: tool.paths + [path], npmRoot: tool.npmRoot)
            } else {
                found[key] = CLITool(name: name, source: source, commands: [command], paths: [path], npmRoot: npmRoot)
            }
        }
    }
    // your own installs first; Homebrew's many libraries last
    let order: [CLITool.Source] = [.npm, .other, .brew]
    return found.values.sorted {
        (order.firstIndex(of: $0.source)!, $0.name.lowercased()) < (order.firstIndex(of: $1.source)!, $1.name.lowercased())
    }
}
