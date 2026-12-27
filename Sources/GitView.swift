import SwiftUI
import AppKit

final class GitModel: ObservableObject {
    static let shared = GitModel()
    enum Show: Hashable { case all, changed, unpushed, accounts }
    @Published var repos: [Repo] = []
    @Published var accounts: [GitAccount] = []
    @Published var show = Show.all
    @Published var search = ""
    @Published var loading = false
    @Published var loaded = false
    @Published var includePrivate = UserDefaults.standard.bool(forKey: "gitPrivate")

    func load() {
        if loading { return }
        loading = true
        let everywhere = includePrivate
        DispatchQueue.global(qos: .userInitiated).async {
            let accounts = readGitAccounts()
            DispatchQueue.main.async { self.accounts = accounts }
            let paths = findRepos(in: NSHomeDirectory(), includePrivate: everywhere)
                .sorted { ($0 as NSString).lastPathComponent.localizedCaseInsensitiveCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
            var repos: [Repo] = []
            for path in paths {
                repos.append(readRepo(path))
                let soFar = repos
                // a refresh keeps the old list on screen until the new one is complete
                DispatchQueue.main.async { if !self.loaded { self.repos = soFar } }
            }
            DispatchQueue.main.async { self.repos = repos; self.loading = false; self.loaded = true }
        }
    }

    func includeEverything() {
        includePrivate = true
        UserDefaults.standard.set(true, forKey: "gitPrivate")
        load()
    }
}

struct GitView: View {
    @ObservedObject var model = GitModel.shared

    var body: some View {
        let shown = model.repos
            .filter { model.show == .changed ? $0.changes > 0 : model.show == .unpushed ? $0.ahead > 0 : true }
            .filter { model.search.isEmpty || $0.path.localizedCaseInsensitiveContains(model.search) || $0.remote.localizedCaseInsensitiveContains(model.search) }
        return VStack(spacing: 16) {
            HStack(spacing: 10) {
                Picker("Show", selection: $model.show) {
                    Text("Repos \(model.repos.count)").tag(GitModel.Show.all)
                    Text("Changed \(model.repos.filter { $0.changes > 0 }.count)").tag(GitModel.Show.changed)
                    Text("Not pushed \(model.repos.filter { $0.ahead > 0 }.count)").tag(GitModel.Show.unpushed)
                    Text("Accounts \(model.accounts.count)").tag(GitModel.Show.accounts)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).disabled(model.show == .accounts)
                InfoButton(title: "Git on this Mac", lines: [
                    (.orange, "Changed", "Files edited or added that are not committed yet."),
                    (.red, "Not pushed", "Commits that are only on this Mac."),
                    (.blue, "Accounts", "Names only. Passwords and tokens are never read."),
                ])
                if model.loading { ProgressView().controlSize(.small) }
                else { Button { model.load() } label: { Image(systemName: "arrow.clockwise") }.help("Read again") }
            }
            if model.show == .accounts {
                List(model.accounts) { account in
                    HStack(spacing: 12) {
                        Image(systemName: account.kind == "SSH key" ? "key" : "person.crop.circle").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name).textSelection(.enabled)
                            if !account.detail.isEmpty { Text(account.detail).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text(account.kind).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            } else {
                List(shown) { repo in row(repo) }
                    .overlay {
                        if shown.isEmpty {
                            if model.loading { ProgressView("Looking for your repositories…") }
                            else if model.loaded { Text("No repositories to show").foregroundStyle(.secondary) }
                        }
                    }
            }
            if !model.includePrivate {
                HStack(spacing: 6) {
                    Text("Desktop, Documents and Downloads are not searched.").foregroundStyle(.secondary)
                    Button("Include them") { model.includeEverything() }.buttonStyle(.link)
                    Spacer()
                }
                .font(.caption)
            }
        }
        .onAppear { if !model.loaded { model.load() } }
    }

    func row(_ repo: Repo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(repo.name)
                Text(repo.remote.isEmpty ? "Only on this Mac" : repo.remote)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(repo.branch).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(width: 100, alignment: .leading)
            state(repo).font(.caption).frame(width: 120, alignment: .leading)
            Button { NSWorkspace.shared.open(URL(fileURLWithPath: repo.path)) } label: { Image(systemName: "folder") }
                .help("Open the folder")
            Button { if let url = URL(string: repo.web) { NSWorkspace.shared.open(url) } } label: { Image(systemName: "safari") }
                .help("Open in the browser").disabled(repo.web.isEmpty)
        }
        .padding(.vertical, 6)
        .help((repo.path as NSString).abbreviatingWithTildeInPath)
    }

    func state(_ repo: Repo) -> some View {
        var parts: [String] = []
        if repo.changes > 0 { parts.append("\(repo.changes) changed") }
        if repo.ahead > 0 { parts.append("\(repo.ahead) to push") }
        if repo.behind > 0 { parts.append("\(repo.behind) to pull") }
        let color: Color = repo.ahead > 0 ? .red : repo.changes > 0 ? .orange : repo.published ? .green : .gray
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(parts.isEmpty ? (repo.published ? "Up to date" : "Not compared") : parts.joined(separator: ", ")).foregroundStyle(.secondary)
        }
    }
}
