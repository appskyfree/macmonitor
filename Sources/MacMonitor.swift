import SwiftUI
import AppKit
import ServiceManagement

struct Proc: Identifiable {
    let pid: Int32
    let uid: UInt32
    let cpu: Double        // percent of one core
    let memory: Int64      // bytes
    let state: String
    let cpuSeconds: Double
    let age: String
    let path: String
    var id: Int32 { pid }
    var name: String { (path as NSString).lastPathComponent }
    /// Outermost .app bundle the process belongs to, else its own name.
    var appName: String {
        if let r = path.range(of: ".app/") {
            return (String(path[..<r.lowerBound]) as NSString).lastPathComponent
        }
        return name
    }
}

enum Kind: String, CaseIterable, Identifiable {
    case apps = "Apps", background = "Background", system = "System"
    var id: String { rawValue }
}

enum Safety {
    case safe, check, keep
    var label: String {
        switch self {
        case .safe: return "Safe to delete"
        case .check: return "Check first"
        case .keep: return "Do not delete"
        }
    }
    var icon: String {
        switch self {
        case .safe: return "trash"
        case .check: return "eye"
        case .keep: return "lock"
        }
    }
    var color: Color {
        switch self {
        case .safe: return .green
        case .check: return .orange
        case .keep: return .red
        }
    }
}

func kind(_ p: Proc) -> Kind {
    let home = NSHomeDirectory()
    if p.path.contains(".app/"),
       ["/Applications/", "/System/Applications/", home + "/Applications/"].contains(where: p.path.hasPrefix)
        || p.path.contains("/AppTranslocation/") {
        return .apps
    }
    let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/bin/", "/Library/Apple/"]
    if p.uid != getuid() || systemPrefixes.contains(where: p.path.hasPrefix) || protected.contains(p.name) {
        return .system
    }
    return .background
}

/// Plain words for the system processes people most often see near the top.
let knownProcesses: [String: String] = [
    "kernel_task": "The core of macOS",
    "launchd": "Starts every other program",
    "WindowServer": "Draws everything on your screen",
    "loginwindow": "Keeps you signed in",
    "Finder": "Your files and desktop",
    "Dock": "The Dock",
    "ControlCenter": "The menu bar controls",
    "mds": "Spotlight search indexing",
    "mds_stores": "Spotlight search indexing",
    "mdworker_shared": "Spotlight search indexing",
    "du": "Measuring folder sizes (the Storage scan uses this)",
    "screencapture": "Taking a screenshot",
    "screencaptureui": "The screenshot tool",
    "coreaudiod": "Sound",
    "airportd": "Wi-Fi",
    "tccd": "Privacy permissions",
    "opendirectoryd": "User accounts",
    "mediaanalysisd": "Looks through your photos in the background",
    "photoanalysisd": "Looks through your photos in the background",
    "cloudd": "iCloud sync",
    "bird": "iCloud Drive sync",
    "backupd": "Time Machine backup",
]

/// Folders worth measuring, with what they hold and whether clearing them is safe.
let places: [(path: String, safety: Safety, note: String)] = [
    ("~/Downloads", .check, "Files you downloaded"),
    ("/Applications", .check, "Your apps. Remove ones you do not use"),
    ("~/GIT", .check, "Your code projects"),
    ("~/Documents", .check, "Your documents"),
    ("~/Desktop", .check, "Files on your desktop"),
    ("~/Movies", .check, "Your videos"),
    ("~/Pictures", .check, "Your photos"),
    ("~/.Trash", .safe, "Trash"),
    ("~/.npm", .safe, "Code packages, they download again"),
    ("~/.cache", .safe, "Temporary files, made again when needed"),
    ("~/Library/Caches", .safe, "App temporary files. Quit the apps first"),
    ("~/Library/Developer", .check, "Xcode and iPhone simulators"),
    ("~/Library/Android", .check, "Android tools. Needed only for Android apps"),
    ("~/Library/Application Support", .keep, "Settings and data of your apps"),
    ("~/Library/Containers", .keep, "Data of your apps"),
    ("~/.vscode-insiders", .keep, "VS Code extensions"),
    ("~/.local", .keep, "Installed tools"),
    ("~/.codex", .keep, "Codex AI settings and history"),
    ("~/.codeium", .check, "Codeium AI data"),
    ("~/.gemini", .check, "Gemini AI data"),
    ("~/.gradle", .check, "Android build files, download again"),
    ("~/.claude", .keep, "Claude settings and chat history"),
    ("/opt", .keep, "Installed tools"),
    ("/Library", .keep, "Shared app and system files"),
    ("/private/var", .keep, "macOS working files, including swap"),
]

/// macOS shows a permission prompt the first time an app reads these.
let privateFolders: Set<String> = ["~/Downloads", "~/Documents", "~/Desktop", "~/Movies", "~/Pictures",
                                   "~/Library/Application Support", "~/Library/Containers"]

struct Tool: Identifiable {
    let name: String
    let about: String
    let bytes: Int64
    let installed: Date
    let neededBy: [String]
    let isApp: Bool
    var id: String { (isApp ? "app:" : "") + name }
    var removeArguments: [String] { ["uninstall", isApp ? "--cask" : "--formula", name] }
    var removeCommand: String { (["brew"] + removeArguments).joined(separator: " ") }
}

/// Tools your code projects run directly. Homebrew cannot know this, so they are locked here.
let workTools: Set<String> = ["node", "git", "gh"]

/// When a process started, to tell it apart from a later one that got the same number.
func startTime(_ pid: Int32) -> Int {
    var info = kinfo_proc()
    var length = MemoryLayout<kinfo_proc>.stride
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &length, nil, 0) == 0, length > 0 else { return 0 }
    return Int(info.kp_proc.p_starttime.tv_sec)
}

func brewPath() -> String? {
    ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile(atPath:))
}

func readTools() -> [Tool]? {
    guard let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
    let prefix = String(brew.dropLast("/bin/brew".count))
    setenv("HOMEBREW_NO_AUTO_UPDATE", "1", 1)
    let data = Data(run(brew, ["info", "--json=v2", "--installed"]).utf8)
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let formulae = root["formulae"] as? [[String: Any]] else { return nil }
    func install(_ f: [String: Any]) -> [String: Any] { (f["installed"] as? [[String: Any]])?.last ?? [:] }

    var neededBy: [String: [String]] = [:]
    for f in formulae {
        let name = f["name"] as? String ?? ""
        for dep in install(f)["runtime_dependencies"] as? [[String: Any]] ?? [] {
            let full = dep["full_name"] as? String ?? ""
            neededBy[(full as NSString).lastPathComponent, default: []].append(name)
        }
    }
    var sizes: [String: Int64] = [:]
    let folders = formulae.compactMap { $0["name"] as? String }.map { prefix + "/Cellar/" + $0 }
    for line in run("/usr/bin/du", ["-skx"] + folders).split(separator: "\n") {
        let parts = line.split(separator: "\t", maxSplits: 1)
        if parts.count == 2, let kb = Int64(parts[0]) { sizes[(String(parts[1]) as NSString).lastPathComponent] = kb * 1024 }
    }
    var tools = formulae.map { f -> Tool in
        let name = f["name"] as? String ?? ""
        return Tool(name: name, about: f["desc"] as? String ?? "", bytes: sizes[name] ?? 0,
                    installed: Date(timeIntervalSince1970: (install(f)["time"] as? Double) ?? 0),
                    neededBy: (neededBy[name] ?? []).sorted() + (workTools.contains(name) ? ["your code projects"] : []),
                    isApp: false)
    }
    for c in root["casks"] as? [[String: Any]] ?? [] {
        let name = c["token"] as? String ?? ""
        let kb = run("/usr/bin/du", ["-skx", prefix + "/Caskroom/" + name]).split(separator: "\t").first.flatMap { Int64($0) }
        tools.append(Tool(name: name, about: c["desc"] as? String ?? "", bytes: (kb ?? 0) * 1024,
                          installed: Date(timeIntervalSince1970: (c["installed_time"] as? Double) ?? 0),
                          neededBy: [], isApp: true))
    }
    return tools
}

/// Apple's own caches are never cleaned, and reading them makes macOS ask for Apple Music access.
let appleCaches = ["com.apple.*", "familycircled", "FamilyCircle", "CloudKit", "GeoServices", "PassKit"]

func measureArguments(_ path: String) -> [String] {
    path.hasSuffix("/Library/Caches") ? ["-skx"] + appleCaches.flatMap { ["-I", $0] } + [path] : ["-skx", path]
}

struct Item: Identifiable {
    let path: String
    let bytes: Int64
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

/// What the user is being asked to move to the Trash.
struct TrashAsk {
    let title: String
    let paths: [String]
    let folder: Folder
}

func children(_ path: String) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    return names.filter { name in
        // macOS keeps its own caches under com.apple; leave them alone.
        name != ".DS_Store" && name != ".localized" && !(path.hasSuffix("/Library/Caches") && (name.hasPrefix("com.apple") || appleCaches.contains(name)))
    }
    .map { path + "/" + $0 }
    .filter { $0 != Bundle.main.bundlePath }
}

struct Row: Identifiable {
    let id: String
    let title: String
    let cpu: Double
    let memory: Int64
    let procs: [Proc]
    let stuck: Bool
    let owned: Bool
    let note: String
}

struct Folder: Identifiable {
    let path: String
    let bytes: Int64
    let note: String
    let safety: Safety
    var id: String { path }
}

func run(_ tool: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["LC_ALL"] = "C"
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func seconds(_ text: Substring) -> Double {
    text.split(whereSeparator: { $0 == ":" || $0 == "-" }).reduce(0) { $0 * 60 + (Double($1) ?? 0) }
}

func readProcesses() -> [Proc] {
    run("/bin/ps", ["-Ao", "pid=,uid=,%cpu=,rss=,state=,time=,etime=,comm="])
        .split(separator: "\n")
        .compactMap { line in
            let f = line.split(separator: " ", maxSplits: 7, omittingEmptySubsequences: true)
            guard f.count == 8, let pid = Int32(f[0]), let uid = UInt32(f[1]) else { return nil }
            return Proc(pid: pid, uid: uid, cpu: Double(f[2]) ?? 0, memory: (Int64(f[3]) ?? 0) * 1024,
                        state: String(f[4]), cpuSeconds: seconds(f[5]), age: String(f[6]),
                        path: String(f[7]).trimmingCharacters(in: .whitespaces))
        }
}

func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// Busy now and has already burned over 30 minutes of processor time.
func isStuck(_ p: Proc) -> Bool { p.cpu > 80 && p.cpuSeconds > 1800 }

let protected: Set<String> = ["kernel_task", "launchd", "WindowServer", "loginwindow", "MacMonitor"]

func canStop(_ p: Proc) -> Bool {
    p.uid == getuid() && p.pid > 1 && p.pid != getpid() && kind(p) != .system
}

final class Model: ObservableObject {
    @Published var procs: [Proc] = []
    @Published var diskTotal: Int64 = 0
    @Published var diskFree: Int64 = 0
    @Published var load: Double = 0
    @Published var swap = ""
    @Published var memoryFree = 0
    @Published var search = ""
    @Published var freeing = false
    @Published var picked: Set<pid_t> = []
    static let shared = Model()
    @Published var opened: Folder?              // folder whose contents are shown
    @Published var items: [Item] = []
    @Published var loadingItems = false
    @Published var trashAsk: TrashAsk?
    @Published var trashed = false              // something is waiting in the Trash
    @Published var confirmingAll = false
    @Published var includePrivate = false
    @Published var tools: [Tool] = []
    @Published var loadingTools = false
    @Published var toolsMessage = ""
    @Published var removing: String?
    @Published var removeAsk: Tool?

    func loadTools() {
        if loadingTools { return }
        loadingTools = true
        toolsMessage = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let found = readTools()
            DispatchQueue.main.async {
                self.loadingTools = false
                if let found { self.tools = found }
                else { self.toolsMessage = "The Homebrew list could not be read because Homebrew was not found or did not answer." }
            }
        }
    }

    func uninstall(_ tool: Tool) {
        guard let brew = brewPath(), removing == nil, tool.neededBy.isEmpty else { return }
        removing = tool.id
        message = "Uninstalling \(tool.name)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: brew)
            process.arguments = tool.removeArguments
            var env = ProcessInfo.processInfo.environment
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            env["HOMEBREW_NO_AUTOREMOVE"] = "1"      // remove only what was asked
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            var ok = false
            if (try? process.run()) != nil {
                process.waitUntilExit()
                ok = process.terminationStatus == 0
            }
            DispatchQueue.main.async {
                self.removing = nil
                if ok {
                    self.tools.removeAll { $0.id == tool.id }
                    self.message = "\(tool.name) was uninstalled. To get it back, run: brew install \(tool.name)"
                    self.loadTools()
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(tool.removeCommand, forType: .string)
                    self.message = "\(tool.name) was not uninstalled because Homebrew refused or needs your password. The command is copied: paste it in Terminal to see why."
                }
            }
        }
    }

    var cleanQueue: [TrashAsk] = []   // exactly the items you confirm
    var onUpdate: (() -> Void)?
    var listVisible: () -> Bool = { true }
    @Published var sortByMemory = false
    @Published var tab = Kind.apps
    @Published var message = ""
    @Published var pending: [Proc] = [] {
        didSet { pendingStarts = Dictionary(pending.map { ($0.pid, startTime($0.pid)) }, uniquingKeysWith: { a, _ in a }) }
    }
    private var pendingStarts: [Int32: Int] = [:]
    @Published var pendingTitle = ""
    @Published var confirming = false
    @Published var folders: [Folder] = []
    @Published var scanning = false
    @Published var scanningName = ""
    @Published var measuredAt: Date?

    let cores = ProcessInfo.processInfo.activeProcessorCount
    let ram = Int64(ProcessInfo.processInfo.physicalMemory)
    private var busy = false
    private var timer: Timer?

    init() {
        loadSavedScan()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        if busy { return }
        busy = true
        // The process list is read only while the main window can be seen; the widget needs just the totals.
        let wantList = procs.isEmpty || listVisible()
        DispatchQueue.global(qos: .userInitiated).async {
            let list = wantList ? readProcesses() : nil
            let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(
                forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            var avg = [0.0, 0.0, 0.0]
            getloadavg(&avg, 3)
            let swapText = run("/usr/sbin/sysctl", ["-n", "vm.swapusage"])
            var free: Int32 = 0
            var length = MemoryLayout<Int32>.size
            sysctlbyname("kern.memorystatus_level", &free, &length, nil, 0)
            DispatchQueue.main.async {
                if let list { self.procs = list }
                self.diskTotal = Int64(values?.volumeTotalCapacity ?? 0)
                self.diskFree = values?.volumeAvailableCapacityForImportantUsage ?? 0
                self.load = avg[0]
                self.memoryFree = Int(free)
                let parts = swapText.split(separator: " ")
                if let i = parts.firstIndex(of: "used"), i + 2 < parts.count { self.swap = String(parts[i + 2]) }
                self.busy = false
                self.onUpdate?()
            }
        }
    }

    var rows: [Row] {
        let shown = procs.filter { kind($0) == tab }
        // Apps: one row per app with all its helpers. Others: one row per program name.
        let groups = Dictionary(grouping: shown) { tab == .apps ? $0.appName : $0.name }
        return groups.map { title, g -> Row in
            let detail = g.count == 1 ? "running for \(g[0].age)" : "\(g.count) parts"
            var note = tab == .system ? (knownProcesses[title] ?? "Part of macOS") : detail
            // the coding engine inside the desktop app has a blank icon and a bare name
            var shownTitle = title
            if g.allSatisfy({ isCodingSession($0.path) }) {
                shownTitle = "AI coding sessions"
                note = "\(g.count) running. Stopping ends those chats"
            }
            return Row(
                id: title,
                title: shownTitle,
                cpu: g.reduce(0) { $0 + $1.cpu },
                memory: g.reduce(0) { $0 + $1.memory },
                procs: g,
                stuck: g.contains(where: isStuck),
                owned: g.contains(where: canStop),
                note: note)
        }
        .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
        .sorted { sortByMemory ? $0.memory > $1.memory : $0.cpu > $1.cpu }
    }

    func ask(_ title: String, _ list: [Proc]) {
        pendingTitle = title
        pending = list.filter(canStop)
        confirming = true
    }

    func stop(force: Bool) {
        let title = pendingTitle
        let targets = pending
        let starts = pendingStarts
        DispatchQueue.global(qos: .userInitiated).async {
            // Check again that each PID still belongs to the same program before signalling it.
            let now = Dictionary(readProcesses().map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
            // the same number and program can be a new process, so the start time must match too
            for p in targets where now[p.pid] == p.path && startTime(p.pid) == starts[p.pid] { kill(p.pid, force ? SIGKILL : SIGTERM) }
            Thread.sleep(forTimeInterval: 2)
            let alive = Set(readProcesses().map(\.pid))
            let left = targets.filter { alive.contains($0.pid) }.count
            DispatchQueue.main.async {
                self.message = left == 0
                    ? "\(title) was stopped."
                    : force
                        ? "\(left) process(es) of \(title) are still running because macOS cannot end them now. Restart the Mac to clear them."
                        : "\(left) process(es) of \(title) are still running because they ignored the request. Use Force Quit."
                self.refresh()
            }
        }
    }

    /// The last measurement is kept, so opening the app does not measure everything again.
    func loadSavedScan() {
        guard let saved = UserDefaults.standard.dictionary(forKey: "folderBytes") as? [String: Int] else { return }
        folders = places.compactMap { place in
            let path = (place.path as NSString).expandingTildeInPath
            guard let bytes = saved[path], bytes > 0 || place.safety == .safe else { return nil }
            return Folder(path: path, bytes: Int64(bytes), note: place.note, safety: place.safety)
        }
        .sorted { $0.bytes > $1.bytes }
        measuredAt = UserDefaults.standard.object(forKey: "measuredAt") as? Date
    }

    func saveScan() {
        let bytes = Dictionary(folders.map { ($0.path, Int($0.bytes)) }, uniquingKeysWith: { a, _ in a })
        UserDefaults.standard.set(bytes, forKey: "folderBytes")
        UserDefaults.standard.set(measuredAt, forKey: "measuredAt")
    }

    func put(_ folder: Folder) {
        var list = folders.filter { $0.path != folder.path }
        if folder.bytes > 0 || folder.safety == .safe { list.append(folder) }
        folders = list.sorted { $0.bytes > $1.bytes }
    }

    func scanStorage() {
        if scanning { return }
        scanning = true
        let wanted = places.filter { includePrivate || !privateFolders.contains($0.path) }
        DispatchQueue.global(qos: .utility).async {
            for place in wanted {
                let path = (place.path as NSString).expandingTildeInPath
                DispatchQueue.main.async { self.scanningName = place.path }
                let kb = run("/usr/bin/du", measureArguments(path)).split(separator: "\t").first.flatMap { Int64($0) }
                let folder = Folder(path: path, bytes: (kb ?? 0) * 1024, note: place.note, safety: place.safety)
                // Show each folder as soon as it is measured.
                DispatchQueue.main.async { self.put(folder) }
            }
            DispatchQueue.main.async {
                self.scanning = false
                self.measuredAt = Date()
                self.saveScan()
            }
        }
    }

    // MARK: Cleaning

    func open(_ folder: Folder) {
        opened = folder
        items = []
        loadingItems = true
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = children(folder.path)
            let output = paths.isEmpty ? "" : run("/usr/bin/du", ["-skx"] + paths)
            let found = output.split(separator: "\n").compactMap { line -> Item? in
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2, let kb = Int64(parts[0]) else { return nil }
                return Item(path: String(parts[1]), bytes: kb * 1024)
            }
            DispatchQueue.main.async {
                if self.opened?.path != folder.path { return }
                self.items = found.sorted { $0.bytes > $1.bytes }
                self.loadingItems = false
            }
        }
    }

    /// Only contents of folders marked Safe or Check first can ever be moved.
    func trash(_ asks: [TrashAsk]) {
        let allowed = asks.filter { $0.folder.safety != .keep }
        DispatchQueue.global(qos: .userInitiated).async {
            var failed: [String] = []
            var moved = 0
            var measured: [Folder] = []
            for ask in allowed {
                // a folder swapped for a link could point anywhere, so nothing in it is touched
                let real = URL(fileURLWithPath: ask.folder.path).resolvingSymlinksInPath().path
                if real != URL(fileURLWithPath: ask.folder.path).standardizedFileURL.path {
                    failed.append((ask.folder.path as NSString).lastPathComponent)
                    continue
                }
                for path in ask.paths where (path as NSString).deletingLastPathComponent == ask.folder.path {
                    do {
                        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                        moved += 1
                    } catch { failed.append((path as NSString).lastPathComponent) }
                }
                let f = ask.folder
                let kb = run("/usr/bin/du", measureArguments(f.path)).split(separator: "\t").first.flatMap { Int64($0) }
                measured.append(Folder(path: f.path, bytes: (kb ?? 0) * 1024, note: f.note, safety: f.safety))
            }
            DispatchQueue.main.async {
                if moved > 0 { self.trashed = true }
                self.message = failed.isEmpty
                    ? "\(moved) item(s) were moved to the Trash. Empty the Trash to get the space back."
                    : "\(moved) item(s) were moved to the Trash. Empty the Trash to get the space back. \(failed.count) stayed because macOS or an open app is using them."
                self.items.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
                measured.forEach(self.put)
                self.saveScan()
            }
        }
    }

    func cleanSafe(_ folder: Folder) {
        trashAsk = TrashAsk(title: "temporary files in \((folder.path as NSString).abbreviatingWithTildeInPath)",
                            paths: children(folder.path), folder: folder)
    }

    func cleanAllSafe() {
        cleanQueue = folders.filter { $0.safety == .safe && !$0.path.hasSuffix("/.Trash") }
            .map { TrashAsk(title: "", paths: children($0.path), folder: $0) }
        confirmingAll = true
    }

    func runCleanAll() {
        trash(cleanQueue)
    }

    var cleanableBytes: Int64 {
        folders.filter { $0.safety == .safe && !$0.path.hasSuffix("/.Trash") }.reduce(0) { $0 + $1.bytes }
    }

    func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
    }

    // MARK: Free memory

    var memoryLow: Bool { memoryFree > 0 && memoryFree < 25 }

    /// Open apps that can be asked to quit, biggest first.
    var quittable: [(app: NSRunningApplication, memory: Int64)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid()
                && $0.bundleIdentifier != "com.apple.finder" }
            .map { app in
                let prefix = (app.bundleURL?.path ?? "?") + "/"
                let used = procs.filter { $0.path.hasPrefix(prefix) }.reduce(0) { $0 + $1.memory }
                return (app, used)
            }
            .sorted { $0.memory > $1.memory }
    }

    func openFreeMemory() {
        // Pre-tick big apps, but never the ones that usually hold running work.
        let keep = ["claude", "code", "terminal", "iterm", "xcode", "codex", "chatgpt"]
        picked = Set(quittable.filter { item in
            let name = (item.app.localizedName ?? "").lowercased()
            return item.memory > 500_000_000 && !keep.contains(where: name.contains)
        }.map(\.app.processIdentifier))
        freeing = true
    }

    func quitPicked() {
        let chosen = quittable.filter { picked.contains($0.app.processIdentifier) }.map(\.app)
        chosen.forEach { $0.terminate() }   // a normal Quit, so apps can ask you to save
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            let open = chosen.filter { !$0.isTerminated }.compactMap(\.localizedName)
            self.message = open.isEmpty
                ? "\(chosen.count) app(s) were quit and their memory is free."
                : "\(open.joined(separator: ", ")) is still open, probably waiting for you to save or confirm."
            self.refresh()
        }
    }
}

struct Card: View {
    let title: String
    let value: String
    let fraction: Double
    let help: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title.bold()).monospacedDigit()
            ProgressView(value: min(max(fraction, 0), 1)).tint(fraction > 0.85 ? .red : .accentColor)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.09)))
        .help(help)
    }
}

final class Flag: ObservableObject { @Published var on = false }
final class PageState: ObservableObject {
    @Published var page = 0 { didSet { if page != oldValue { Model.shared.message = "" } } }
    @Published var hideCleanCard = false
    @Published var folderSearch = ""
    @Published var folderShow: Safety?          // nil shows every folder
    @Published var toolSearch = ""
    @Published var show = 0
    @Published var newestFirst = true
}

/// A status shown as a small symbol with plain grey text.
struct Status: View {
    let text: String
    let icon: String
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 14)).foregroundStyle(color).frame(width: 20)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
        .frame(width: 190, alignment: .leading)
    }
}

struct InfoButton: View {
    let title: String
    let lines: [(Color, String, String)]
    @StateObject private var shown = Flag()
    var body: some View {
        Button { shown.on.toggle() } label: { Image(systemName: "info.circle").font(.title3) }
            .buttonStyle(.borderless)
            .help("What do these mean?")
            .popover(isPresented: $shown.on, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.headline)
                    ForEach(lines.indices, id: \.self) { i in
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(lines[i].0).frame(width: 9, height: 9).padding(.top, 4)
                            (Text(lines[i].1).bold() + Text("  " + lines[i].2))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16).frame(width: 340)
            }
    }
}

func isCodingSession(_ path: String) -> Bool { path.contains("/claude-code") && path.hasSuffix("/claude") }

/// Looking an icon up is slow enough to matter when the list redraws every few seconds, so keep each one.
let iconCache = NSCache<NSString, NSImage>()

func appIcon(_ app: String) -> NSImage {
    if let icon = iconCache.object(forKey: app as NSString) { return icon }
    let icon = NSWorkspace.shared.icon(forFile: app)
    iconCache.setObject(icon, forKey: app as NSString)
    return icon
}

struct AppIcon: View {
    let path: String
    var body: some View {
        if isCodingSession(path) {
            Image(systemName: "terminal").font(.system(size: 17)).frame(width: 26, height: 26).foregroundStyle(.secondary)
        } else if let r = path.range(of: ".app/") {
            Image(nsImage: appIcon(String(path[..<r.lowerBound]) + ".app"))
                .resizable().frame(width: 26, height: 26)
        } else {
            Image(systemName: "gearshape").frame(width: 26, height: 26).foregroundStyle(.secondary)
        }
    }
}

struct ContentView: View {
    @ObservedObject var model = Model.shared
    @StateObject private var ui = PageState()

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 6) {
                pageTab("Running", "waveform.path.ecg", 0)
                pageTab("Storage", "internaldrive", 1)
                pageTab("Brew tools", "shippingbox", 2)
                pageTab("MCP", "point.3.connected.trianglepath.dotted", 3)
                pageTab("CLI", "terminal", 4)
                pageTab("Git", "arrow.triangle.branch", 5)
                Spacer()
            }
            .padding(10)
            .frame(width: 168)
            .background(Color.secondary.opacity(0.07))
            Divider()
            VStack(spacing: 14) {
            HStack {
                Text(["Running", "Storage", "Brew tools", "MCP servers", "Terminal tools", "Git"][ui.page]).font(.title.bold())
                Spacer()
                if ui.page < 2 {
                Button { (NSApp.delegate as? AppDelegate)?.toggleWidget() } label: {
                    Label("Widget", systemImage: "macwindow.on.rectangle")
                }
                .help("Show or hide the small always-visible card")
                Button { model.openFreeMemory() } label: { Label("Free memory", systemImage: "bolt.fill") }
                    .buttonStyle(.borderedProminent)
                    .tint(model.memoryLow ? .red : .accentColor)
                }
            }
                // the gauges matter for what is running and what is stored, not on the tool pages
                if ui.page < 2 {
            HStack(spacing: 12) {
                Card(title: "Disk free", value: size(model.diskFree),
                     fraction: model.diskTotal > 0 ? 1 - Double(model.diskFree) / Double(model.diskTotal) : 0,
                     help: "Total disk: \(size(model.diskTotal))")
                Card(title: "Memory free", value: "\(model.memoryFree)%",
                     fraction: 1 - Double(model.memoryFree) / 100,
                     help: "\(model.ram / 1_073_741_824) GB of memory, swap used \(model.swap)")
                Card(title: "Load", value: String(format: "%.1f", model.load),
                     fraction: model.load / Double(model.cores),
                     help: "A load above \(model.cores) means programs are waiting for the processor.")
            }
                }
            if ui.page == 0 { processes } else if ui.page == 1 { storage } else if ui.page == 2 { brewTools } else if ui.page == 3 { MCPView() } else if ui.page == 4 { CLIView() } else { GitView() }
            if !model.message.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill").font(.title2).foregroundStyle(Color.accentColor)
                    Text(model.message).frame(maxWidth: .infinity, alignment: .leading)
                    if model.trashed && ui.page == 1 { Button("Open Trash") { model.openTrash() } }
                    closeButton { model.message = "" }
                }
            }
        }
            .padding(18)
        }
        .frame(minWidth: 860, minHeight: 560)
        .focusEffectDisabled()   // no blue focus box around buttons
        .confirmationDialog("Stop \(model.pendingTitle)?", isPresented: $model.confirming) {
            Button("Quit") { model.stop(force: false) }
            Button("Force Quit", role: .destructive) { model.stop(force: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops \(model.pending.count) process(es). Unsaved work in them will be lost.")
        }
        .sheet(isPresented: $model.freeing) { freeSheet }
    }

    func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").font(.caption.bold()) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(6)
            .background(Circle().fill(Color.secondary.opacity(0.12)))
            .focusable(false)
            .help("Close")
    }

    func pageTab(_ title: String, _ icon: String, _ index: Int) -> some View {
        let selected = ui.page == index
        return Button { ui.page = index } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 22)
                Text(title)
                Spacer()
            }
            .font(.body.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor : .clear))
            .foregroundStyle(selected ? Color.white : .primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    var processes: some View {
        let rows = model.rows
        let stuck = model.procs.filter { isStuck($0) && canStop($0) }
        return VStack(spacing: 10) {
            if !stuck.isEmpty {
                HStack {
                    Text("Looks stuck: \(stuck.map(\.name).joined(separator: ", "))").foregroundStyle(.red).lineLimit(1)
                    Spacer()
                    Button("Stop stuck…") { model.ask("the stuck processes", stuck) }
                }
            }
            HStack(spacing: 10) {
                Picker("Show", selection: $model.tab) {
                    ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder)
                InfoButton(title: "Which can I stop?", lines: [
                    (.green, "Apps", "Programs you opened. Safe to quit. Save your work first."),
                    (.orange, "Background", "Helpers with no window. Stop one only if you know it or it is stuck."),
                    (.red, "System", "Parts of macOS. Do not stop them. Their button is turned off."),
                ])
                Picker("Sort", selection: $model.sortByMemory) {
                    Text("CPU").tag(false)
                    Text("Memory").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            List(rows) { row in
                HStack(spacing: 10) {
                    AppIcon(path: row.procs[0].path)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).foregroundStyle(row.stuck ? .red : .primary).lineLimit(1)
                        Text(row.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(String(format: "%.1f%%", row.cpu)).monospacedDigit().frame(width: 62, alignment: .trailing)
                    Text(size(row.memory)).monospacedDigit().frame(width: 84, alignment: .trailing)
                    Group {
                        if row.owned {
                            Button("Stop") { model.ask(row.title, row.procs) }
                        } else {
                            Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Do not stop this")
                        }
                    }
                    .frame(width: 60)
                }
                .padding(.vertical, 5)
            }
        }
    }

    var storage: some View {
        let shown = model.folders
            .filter { ui.folderShow == nil || $0.safety == ui.folderShow }
            .filter { ui.folderSearch.isEmpty || $0.path.localizedCaseInsensitiveContains(ui.folderSearch) }
        func count(_ safety: Safety) -> Int { model.folders.filter { $0.safety == safety }.count }
        return VStack(spacing: 16) {
            HStack(spacing: 10) {
                Picker("Show", selection: $ui.folderShow) {
                    Text("All \(model.folders.count)").tag(Safety?.none)
                    Text("Safe \(count(.safe))").tag(Safety?.some(.safe))
                    Text("Check \(count(.check))").tag(Safety?.some(.check))
                    Text("Keep \(count(.keep))").tag(Safety?.some(.keep))
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $ui.folderSearch).textFieldStyle(.roundedBorder)
                InfoButton(title: "What can I delete?", lines: [
                    (.green, "Safe to delete", "Temporary files, made again when needed. Press the trash icon."),
                    (.orange, "Check first", "Your own files. Press the list icon and delete only what you do not need."),
                    (.red, "Do not delete", "Deleting these can break apps or lose data."),
                ])
                Button("Scan again") { model.scanStorage() }.disabled(model.scanning)
            }
            // Shown only when there is something to do, so the list gets the room.
            if model.scanning || (model.cleanableBytes > 0 && !ui.hideCleanCard) {
                HStack(spacing: 14) {
                    if model.scanning {
                        ProgressView().controlSize(.small)
                        Text("Measuring \(model.scanningName)…")
                        Spacer()
                    } else {
                        Text("\(size(model.cleanableBytes)) of temporary files can be cleaned. Quit your apps first.")
                        Spacer()
                        Button { model.cleanAllSafe() } label: { Label("Clean up", systemImage: "trash") }
                            .buttonStyle(.borderedProminent)
                        closeButton { ui.hideCleanCard = true }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.07)))
            }
            List(shown) { folder in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text((folder.path as NSString).abbreviatingWithTildeInPath)
                        Text(folder.note).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Status(text: folder.safety.label, icon: folder.safety.icon, color: folder.safety.color)
                    Text(folder.bytes == 0 ? "Empty" : size(folder.bytes)).monospacedDigit().frame(width: 84, alignment: .trailing)
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: folder.path)) } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                    Group {
                        if folder.path.hasSuffix("/.Trash") {
                            Button { model.openTrash() } label: { Image(systemName: "arrow.up.forward.app") }
                                .help("Open the Trash to empty it")
                        } else if folder.safety == .safe && folder.bytes == 0 {
                            Image(systemName: "minus").foregroundStyle(.tertiary).help("Already empty")
                        } else if folder.safety == .safe {
                            Button { model.cleanSafe(folder) } label: { Image(systemName: "trash") }
                                .help("Move these files to the Trash")
                        } else if folder.safety == .check {
                            Button { model.open(folder) } label: { Image(systemName: "list.bullet") }
                                .help("See what is inside and delete items")
                        } else {
                            Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Do not delete")
                        }
                    }
                    .frame(width: 40)
                }
                .padding(.vertical, 8)
            }
            HStack(spacing: 6) {
                if let measured = model.measuredAt {
                    Text("Measured \(measured.formatted(date: .abbreviated, time: .shortened)).")
                }
                if !model.includePrivate && !model.scanning {
                    Text("Your private folders are not included.")
                    Button("Include them") { model.includePrivate = true; model.scanStorage() }
                        .buttonStyle(.link)
                        .help("Downloads, Documents, Desktop, Movies, Pictures and app data. macOS will ask you to allow each one.")
                }
                Spacer()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { if model.folders.isEmpty { model.scanStorage() } }
        .sheet(item: $model.opened) { folderSheet($0) }
        .confirmationDialog("Move to the Trash?", isPresented: Binding(
            get: { model.trashAsk != nil && model.opened == nil },
            set: { if !$0 { model.trashAsk = nil } }), presenting: model.trashAsk) { ask in
            Button("Move to Trash", role: .destructive) { model.trash([ask]) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text("This moves the \(ask.title) to the Trash. You can put them back until you empty it.")
        }
        .confirmationDialog("Clean up temporary files?", isPresented: $model.confirmingAll) {
            Button("Move to Trash", role: .destructive) { model.runCleanAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("About \(size(model.cleanableBytes)) goes to the Trash from: \(model.cleanQueue.map { ($0.folder.path as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")).")
        }
    }

    var brewTools: some View {
        let shown = model.tools
            .filter { ui.toolSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(ui.toolSearch)
                || $0.about.localizedCaseInsensitiveContains(ui.toolSearch) }
            .filter { ui.show == 0 || (ui.show == 1) == $0.neededBy.isEmpty }
            .sorted { ui.newestFirst ? $0.installed > $1.installed : $0.bytes > $1.bytes }
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("Show", selection: $ui.show) {
                    Text("All \(model.tools.count)").tag(0)
                    Text("Removable \(model.tools.filter { $0.neededBy.isEmpty }.count)").tag(1)
                    Text("Needed \(model.tools.filter { !$0.neededBy.isEmpty }.count)").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $ui.toolSearch).textFieldStyle(.roundedBorder)
                InfoButton(title: "Which tool can I remove?", lines: [
                    (.red, "Needed", "Other tools use it. Do not remove it."),
                    (.orange, "Removable", "No Homebrew tool uses it. Your projects or AI agents still might, so check first."),
                ])
                Picker("Sort", selection: $ui.newestFirst) {
                    Text("Newest").tag(true)
                    Text("Biggest").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button { model.loadTools() } label: { Image(systemName: "arrow.clockwise") }.help("Read the list again")
            }
            if model.loadingTools {
                ProgressView("Reading Homebrew…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.toolsMessage.isEmpty {
                Text(model.toolsMessage).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown) { tool in
                    HStack(spacing: 10) {
                        Image(systemName: tool.isApp ? "macwindow" : "shippingbox").frame(width: 24).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.name)
                            Text(tool.about).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text("Installed \(tool.installed.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        let needed = !tool.neededBy.isEmpty
                        Status(text: workTools.contains(tool.name) ? "Keep, your work uses it"
                                   : needed ? "Needed by \(tool.neededBy.count)" : "Nothing needs it",
                               icon: needed ? "lock" : "trash",
                               color: needed ? .indigo : .orange)
                            .help(needed ? "Used by: " + tool.neededBy.joined(separator: ", ") : "No Homebrew tool depends on it")
                        Text(size(tool.bytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
                        Group {
                            if needed {
                                Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Do not remove")
                            } else {
                                if model.removing == tool.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button { model.removeAsk = tool } label: { Image(systemName: "trash") }
                                        .help("Uninstall")
                                        .disabled(model.removing != nil)
                                }
                            }
                        }
                        .frame(width: 36)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .onAppear { if model.tools.isEmpty { model.loadTools() } }
        .confirmationDialog("Uninstall \(model.removeAsk?.name ?? "this tool")?", isPresented: Binding(
            get: { model.removeAsk != nil },
            set: { if !$0 { model.removeAsk = nil } }), presenting: model.removeAsk) { tool in
            Button("Uninstall", role: .destructive) { model.uninstall(tool) }
            Button("Cancel", role: .cancel) {}
        } message: { tool in
            Text("This removes \(tool.name) (\(size(tool.bytes))). It does not go to the Trash. Your own projects or AI agents may still use it. You can install it again with brew install.")
        }
    }

    func folderSheet(_ folder: Folder) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text((folder.path as NSString).abbreviatingWithTildeInPath).font(.title2.bold())
            Text("Biggest first. Delete only what you know you do not need.").foregroundStyle(.secondary)
            if model.loadingItems {
                ProgressView("Measuring…").frame(maxWidth: .infinity, minHeight: 320)
            } else if model.items.isEmpty {
                Text("Nothing here can be shown. The folder is empty or macOS did not allow access to it.")
                    .frame(maxWidth: .infinity, minHeight: 320)
            } else {
                List(model.items) { item in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(width: 26, height: 26)
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(size(item.bytes)).monospacedDigit()
                        Button {
                            model.trashAsk = TrashAsk(title: "item \"\(item.name)\" (\(size(item.bytes)))",
                                                      paths: [item.path], folder: folder)
                        } label: { Image(systemName: "trash") }
                        .help("Move to the Trash")
                    }
                    .padding(.vertical, 3)
                }
                .frame(minHeight: 320)
            }
            HStack {
                if !model.message.isEmpty { Text(model.message).font(.callout).lineLimit(2) }
                Spacer()
                Button("Done") { model.opened = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 580)
        .confirmationDialog("Move to the Trash?", isPresented: Binding(
            get: { model.trashAsk != nil },
            set: { if !$0 { model.trashAsk = nil } }), presenting: model.trashAsk) { ask in
            Button("Move to Trash", role: .destructive) { model.trash([ask]) }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text("This moves the \(ask.title) to the Trash. You can put it back until you empty it.")
        }
    }

    var freeSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Free memory").font(.title2.bold())
            Text("Tick the apps to quit. Each one gets a normal Quit, so it can ask you to save.")
                .foregroundStyle(.secondary)
            List(model.quittable, id: \.app.processIdentifier) { item in
                Toggle(isOn: Binding(
                    get: { model.picked.contains(item.app.processIdentifier) },
                    set: { on in
                        if on { model.picked.insert(item.app.processIdentifier) }
                        else { model.picked.remove(item.app.processIdentifier) }
                    })) {
                    HStack {
                        if let icon = item.app.icon { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
                        Text(item.app.localizedName ?? "App")
                        Spacer()
                        Text("about " + size(item.memory)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .padding(.vertical, 3)
            }
            .frame(height: 280)
            HStack {
                Spacer()
                Button("Cancel") { model.freeing = false }.keyboardShortcut(.cancelAction)
                Button("Quit \(model.picked.count) app(s)") {
                    model.freeing = false
                    model.quitPicked()
                }
                .buttonStyle(.borderedProminent).disabled(model.picked.isEmpty)
            }
        }
        .padding(20).frame(width: 440)
    }
}

/// The small always-on-top card.
/// A ring with its number inside. Drawn here so it keeps its colour while the app is in the background.
struct Ring: View {
    let name: String
    let value: String
    let fraction: Double
    let color: Color

    var body: some View {
        let shown = min(max(fraction, 0), 1)
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke((shown > 0.85 ? Color.red : color).opacity(0.18), lineWidth: 6)
                Circle().trim(from: 0, to: shown)
                    .stroke(shown > 0.85 ? Color.red : color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(value).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.7).lineLimit(1).padding(.horizontal, 7)
            }
            .frame(width: 54, height: 54)
            Text(name).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

struct WidgetView: View {
    @ObservedObject var model = Model.shared
    let open: () -> Void
    let free: () -> Void
    let close: () -> Void

    func action(_ title: String, _ color: Color, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(color)
                .frame(maxWidth: .infinity).frame(height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "gauge.medium").foregroundStyle(.blue)
                Text("Mac Monitor").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide widget")
            }
            HStack(spacing: 14) {
                Ring(name: "Memory used", value: "\(100 - model.memoryFree)%",
                     fraction: 1 - Double(model.memoryFree) / 100, color: .blue)
                // the ring shows how full the disk is; the number is what is left
                Ring(name: "GB free", value: String(format: "%.0f", Double(model.diskFree) / 1_000_000_000),
                     fraction: model.diskTotal > 0 ? 1 - Double(model.diskFree) / Double(model.diskTotal) : 0,
                     color: .teal)
                Ring(name: "Load", value: String(format: "%.1f", model.load),
                     fraction: model.load / Double(model.cores), color: .indigo)
            }
        }
        .padding([.horizontal, .top], 14)
        .padding(.bottom, 12)
            Divider()
            HStack(spacing: 0) {
                action("Open app", .primary, open)
                Divider().frame(height: 34)
                action("Free memory", .blue, free)
            }
        }
        .frame(width: 232)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.primary.opacity(0.08)))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = Model.shared
    var window: NSWindow!
    var widget: NSPanel!
    var status: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Mac Monitor"
        window.contentViewController = NSHostingController(rootView: ContentView())
        window.setContentSize(NSSize(width: 920, height: 660))
        window.isReleasedWhenClosed = false
        window.center()

        let view = NSHostingView(rootView: WidgetView(
            open: { [weak self] in self?.showWindow() },
            free: { [weak self] in self?.freeMemory() },
            close: { [weak self] in self?.setWidget(false) }))
        view.setFrameSize(view.fittingSize)
        widget = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        widget.contentView = view
        widget.isFloatingPanel = true
        widget.level = .floating
        widget.hidesOnDeactivate = false
        widget.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        widget.isMovableByWindowBackground = true
        widget.backgroundColor = .clear
        widget.isOpaque = false
        widget.hasShadow = true
        if !widget.setFrameUsingName("widget"), let screen = NSScreen.main?.visibleFrame {
            widget.setFrameOrigin(NSPoint(x: screen.maxX - view.fittingSize.width - 16,
                                          y: screen.minY + 16))
        }
        widget.setContentSize(view.fittingSize)   // a saved frame may have the size of an older design
        widget.setFrameAutosaveName("widget")
        keepWidgetOnScreen()
        if UserDefaults.standard.object(forKey: "widget") as? Bool ?? true { widget.orderFrontRegardless() }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "gauge.medium", accessibilityDescription: "Mac Monitor")
        status.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu

        model.listVisible = { [weak self] in self?.window.occlusionState.contains(.visible) ?? false }
        model.onUpdate = { [weak self] in
            guard let self else { return }
            self.status.button?.title = " \(100 - self.model.memoryFree)%"
        }
        makeMainMenu()
        showWindow()
    }

    func makeMainMenu() {
        let bar = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "Quit Mac Monitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for sub in [app, edit, windows] {
            let item = NSMenuItem()
            item.submenu = sub
            bar.addItem(item)
        }
        NSApp.mainMenu = bar
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, _ on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        add("Memory used \(100 - model.memoryFree)%", nil)
        add("Disk free \(size(model.diskFree))", nil)
        menu.addItem(.separator())
        add("Open Mac Monitor", #selector(showWindow))
        add("Free memory…", #selector(freeMemory))
        add("Show widget", #selector(toggleWidget), widget.isVisible)
        add("Open at login", #selector(toggleLogin), SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add("Quit Mac Monitor", #selector(quit))
    }

    @objc func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.refresh()
    }
    @objc func freeMemory() {
        showWindow()
        model.refresh()
        model.openFreeMemory()
    }
    func setWidget(_ on: Bool) {
        keepWidgetOnScreen()
        UserDefaults.standard.set(on, forKey: "widget")
        if on { widget.orderFrontRegardless() } else { widget.orderOut(nil) }
    }
    /// A saved position may no longer fit: a wider design, or a smaller or unplugged display.
    func keepWidgetOnScreen() {
        guard let area = (widget.screen ?? NSScreen.main)?.visibleFrame else { return }
        let gap: CGFloat = 16, size = widget.frame.size
        widget.setFrameOrigin(NSPoint(x: min(max(widget.frame.minX, area.minX + gap), area.maxX - size.width - gap),
                                      y: min(max(widget.frame.minY, area.minY + gap), area.maxY - size.height - gap)))
    }

    @objc func toggleWidget() { setWidget(!widget.isVisible) }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            model.message = "macOS did not change the login setting. Add Mac Monitor in System Settings, General, Login Items."
            showWindow()
        }
    }
    @objc func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return true
    }
}

@main
enum MacMonitorApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
