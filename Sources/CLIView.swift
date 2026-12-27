import SwiftUI

final class CLIModel: ObservableObject {
    static let shared = CLIModel()
    @Published var tools: [CLITool] = []
    @Published var loaded = false
    @Published var show: CLITool.Source?
    @Published var search = ""
    @Published var ask: CLITool?
    @Published var busy = ""
    @Published var message = ""

    func load() {
        DispatchQueue.global().async {
            let tools = readCLITools()
            DispatchQueue.main.async { self.tools = tools; self.loaded = true }
        }
    }

    func remove(_ tool: CLITool) {
        busy = tool.id
        message = ""
        DispatchQueue.global().async {
            let result = Self.uninstall(tool)
            DispatchQueue.main.async { self.busy = ""; self.message = result; self.load() }
        }
    }

    static func uninstall(_ tool: CLITool) -> String {
        // checked here too, not only by hiding the button
        if keptTools.contains(tool.name) || tool.commands.contains(where: keptTools.contains) {
            return "\(tool.name) was not removed because this Mac's own work depends on it."
        }
        if let root = tool.npmRoot {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["npm", "uninstall", "-g", "--prefix", root, tool.name]
            process.environment = toolEnvironment()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return "\(tool.name) was not removed because npm could not be started." }
            process.waitUntilExit()
            return process.terminationStatus == 0 ? "\(tool.name) was uninstalled with npm."
                : "\(tool.name) was not removed because npm reported a problem. It may need your password; run npm uninstall -g \(tool.name) in Terminal."
        }
        var moved = 0
        for path in tool.paths {
            if (try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)) != nil { moved += 1 }
        }
        return moved == tool.paths.count
            ? "\(tool.name) was moved to the Trash. Any settings it saved are still on your Mac."
            : "\(tool.name) was not fully removed because this Mac did not allow it. It may need your password."
    }
}

struct CLIView: View {
    @ObservedObject var model = CLIModel.shared

    var body: some View {
        let shown = model.tools
            .filter { model.show == nil || $0.source == model.show }
            .filter { tool in model.search.isEmpty || ([tool.name] + tool.commands).contains { $0.localizedCaseInsensitiveContains(model.search) } }
        func count(_ source: CLITool.Source) -> Int { model.tools.filter { $0.source == source }.count }
        return VStack(spacing: 16) {
            HStack(spacing: 10) {
                Picker("Show", selection: $model.show) {
                    Text("All \(model.tools.count)").tag(CLITool.Source?.none)
                    Text("npm \(count(.npm))").tag(CLITool.Source?.some(.npm))
                    Text("Brew \(count(.brew))").tag(CLITool.Source?.some(.brew))
                    Text("Other \(count(.other))").tag(CLITool.Source?.some(.other))
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder)
                InfoButton(title: "Where tools come from", lines: [
                    (.red, "npm", "Installed with Node's installer. Can be uninstalled here."),
                    (.orange, "Brew", "Installed with Homebrew. Remove it on the Brew tools page."),
                    (.blue, "Other", "Installed by its own installer. Removing moves the command to the Trash."),
                ])
                Button { model.load() } label: { Image(systemName: "arrow.clockwise") }.help("Read again")
            }
            List(shown) { tool in
                HStack(spacing: 12) {
                    Image(systemName: "terminal").foregroundStyle(.secondary).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.name)
                        Text("Type: " + tool.commands.prefix(5).joined(separator: ", ") + (tool.commands.count > 5 ? "…" : ""))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(tool.source.rawValue).font(.callout).foregroundStyle(.secondary).frame(width: 50, alignment: .leading)
                    Group {
                        if model.busy == tool.id { ProgressView().controlSize(.small) }
                        else if keptTools.contains(tool.name) {
                            Image(systemName: "lock").foregroundStyle(.secondary).help("Kept: your work uses it")
                        } else if tool.source == .brew {
                            Image(systemName: "shippingbox").foregroundStyle(.tertiary).help("Remove it on the Brew tools page")
                        } else {
                            Button { model.ask = tool } label: { Image(systemName: "trash") }
                                .help("Remove").disabled(!model.busy.isEmpty)
                        }
                    }
                    .frame(width: 40)
                }
                .padding(.vertical, 6)
                .help(tool.paths.first ?? "")
            }
            if !model.message.isEmpty {
                HStack(spacing: 10) {
                    Text(model.message).frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
            }
        }
        .overlay { if !model.loaded { ProgressView("Looking for your tools…") } }
        .onAppear { model.load() }
        .confirmationDialog("Remove \(model.ask?.name ?? "tool")?", isPresented: Binding(
            get: { model.ask != nil }, set: { if !$0 { model.ask = nil } }), presenting: model.ask) { tool in
            Button("Remove", role: .destructive) { model.remove(tool) }
            Button("Cancel", role: .cancel) {}
        } message: { tool in
            Text(tool.npmRoot != nil
                 ? "This runs npm uninstall for \(tool.name). To get it back you install it again."
                 : "This moves \(tool.paths.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")) to the Trash.")
        }
    }
}
