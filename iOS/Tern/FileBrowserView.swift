import QuickLook
import SwiftUI
import TernKit
import TernTerminal
import UniformTypeIdentifiers

/// Browses the server's files over SFTP on the session's own connection: open or share a
/// file, upload from Files, make folders, rename and delete.
struct FileBrowserView: View {
    @ObservedObject var session: TerminalSession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = FileBrowser()
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let home = browser.home {
                    DirectoryView(browser: browser, directory: home)
                } else if let error = browser.error {
                    ContentUnavailableView {
                        Label("Can't Open Files", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { Task { await browser.start(session) } }
                    }
                } else {
                    ProgressView("Opening SFTP…")
                }
            }
            .navigationDestination(for: String.self) { DirectoryView(browser: browser, directory: $0) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let transfer = browser.transfer { TransferBar(transfer: transfer) { browser.cancelTransfer() } }
        }
        .quickLookPreview($browser.preview)
        .task { await browser.start(session) }
        .onDisappear { browser.stop() }
        .onChange(of: session.state) { _, state in
            if case .closed = state { dismiss() }
        }
    }
}

/// One folder's listing.
private struct DirectoryView: View {
    @ObservedObject var browser: FileBrowser
    let directory: String

    @State private var entries: [SFTPEntry]?
    @State private var error: String?
    @State private var importing = false
    @State private var naming: Naming?
    @State private var newName = ""
    @State private var deleting: SFTPEntry?

    private enum Naming: Identifiable {
        case newFolder
        case rename(SFTPEntry)
        var id: String { if case .rename(let e) = self { return e.path }; return "new" }
    }

    private var visible: [SFTPEntry] {
        (entries ?? []).filter { browser.showHidden || !$0.isHidden }
    }

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            ForEach(visible) { entry in
                row(entry)
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = entry }
                        Button("Rename") { newName = entry.name; naming = .rename(entry) }.tint(.indigo)
                    }
                    .contextMenu {
                        if entry.kind != .directory {
                            Button { open(entry) } label: { Label("Open", systemImage: "eye") }
                        }
                        Button { newName = entry.name; naming = .rename(entry) } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { deleting = entry } label: { Label("Delete", systemImage: "trash") }
                    }
            }
        }
        .overlay {
            if entries == nil && error == nil {
                ProgressView()
            } else if entries?.isEmpty == false && visible.isEmpty || entries?.isEmpty == true {
                ContentUnavailableView("Empty Folder", systemImage: "folder",
                                       description: Text(entries?.isEmpty == true ? "Upload files with the + button." : "Only hidden files are here."))
            }
        }
        .navigationTitle(directory == "/" ? "/" : (directory as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { importing = true } label: { Label("Upload Files…", systemImage: "square.and.arrow.up") }
                    Button { newName = ""; naming = .newFolder } label: { Label("New Folder…", systemImage: "folder.badge.plus") }
                    Divider()
                    Toggle(isOn: $browser.showHidden) { Label("Show Hidden Files", systemImage: "eye") }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(browser.transfer != nil)
            }
        }
        .refreshable { await load() }
        .task {
            await load()
            #if DEBUG
            if DemoMode.screen == "files-open",
               let readme = entries?.first(where: { $0.name.lowercased().hasPrefix("readme") && $0.kind == .file }) { open(readme) }
            #endif
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                error = await browser.upload(urls, to: directory)
                await load()
            }
        }
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { naming = nil }
            Button(namingAction) { commitName() }
                .disabled(!Self.isValidName(newName))
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let entry = deleting { Task { error = await browser.delete(entry); await load() } }
                deleting = nil
            }
        } message: {
            Text("This deletes it on the server, and can't be undone.")
        }
    }

    @ViewBuilder
    private func row(_ entry: SFTPEntry) -> some View {
        let label = HStack(spacing: 12) {
            Image(systemName: Self.icon(for: entry))
                .foregroundStyle(entry.kind == .directory ? Color.accentColor : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Text(Self.details(for: entry)).font(.caption).foregroundStyle(.secondary)
            }
        }
        if entry.kind == .directory {
            NavigationLink(value: entry.path) { label }
        } else {
            Button { open(entry) } label: { label }
                .tint(.primary)
                .disabled(browser.transfer != nil)
        }
    }

    private func open(_ entry: SFTPEntry) {
        Task { error = await browser.open(entry) }
    }

    private func load() async {
        do {
            entries = try await browser.list(directory)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var namingTitle: String {
        if case .rename(let entry) = naming { return "Rename “\(entry.name)”" }
        return "New Folder"
    }

    private var namingAction: String { naming.map { if case .rename = $0 { return "Rename" }; return "Create" } ?? "OK" }

    private var deleteTitle: String {
        guard let deleting else { return "" }
        return deleting.kind == .directory ? "Delete the folder “\(deleting.name)”?" : "Delete “\(deleting.name)”?"
    }

    private func commitName() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard Self.isValidName(name), let naming else { return }
        self.naming = nil
        Task {
            switch naming {
            case .newFolder:
                error = await browser.run { try await $0.makeDirectory(SFTPClient.join(directory, name)) }
            case .rename(let entry):
                error = await browser.run { try await $0.rename(entry.path, to: SFTPClient.join(directory, name)) }
            }
            await load()
        }
    }

    static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed != "." && trimmed != ".." && !trimmed.contains("/")
    }

    static func icon(for entry: SFTPEntry) -> String {
        switch entry.kind {
        case .directory: return "folder.fill"
        case .symlink: return "arrow.turn.up.right"
        case .other: return "questionmark.square.dashed"
        case .file:
            let type = UTType(filenameExtension: (entry.name as NSString).pathExtension)
            if type?.conforms(to: .image) == true { return "photo" }
            if type?.conforms(to: .sourceCode) == true || type?.conforms(to: .script) == true { return "chevron.left.forwardslash.chevron.right" }
            if type?.conforms(to: .text) == true { return "doc.text" }
            if type?.conforms(to: .archive) == true { return "doc.zipper" }
            return "doc"
        }
    }

    static func details(for entry: SFTPEntry) -> String {
        var parts: [String] = []
        if entry.kind == .file, let size = entry.size {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if entry.kind == .symlink { parts.append("Link") }
        if let modified = entry.modified { parts.append(modified.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: ", ")
    }
}

/// Upload or download progress, with Cancel.
private struct TransferBar: View {
    let transfer: FileBrowser.Transfer
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: transfer.isUpload ? "arrow.up.circle" : "arrow.down.circle").font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(transfer.name).font(.callout).lineLimit(1).truncationMode(.middle)
                if let fraction = transfer.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            Button("Cancel", action: cancel).buttonStyle(.bordered)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding()
    }
}

/// Holds the SFTP session and runs transfers for the browser.
@MainActor
final class FileBrowser: ObservableObject {
    struct Transfer: Equatable {
        var name: String
        var isUpload: Bool
        var done: Int64 = 0
        var total: Int64?
        var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(1, Double(done) / Double(total))
        }
    }

    @Published private(set) var home: String?
    @Published private(set) var error: String?
    @Published private(set) var transfer: Transfer?
    @Published var preview: URL?
    @Published var showHidden = false

    private var client: SFTPClient?
    private var transferTask: Task<Void, Error>?
    private let downloads = FileManager.default.temporaryDirectory.appendingPathComponent("Tern Downloads", isDirectory: true)

    func start(_ session: TerminalSession) async {
        guard client == nil else { return }
        error = nil
        do {
            let client = try await session.openSFTP()
            self.client = client
            home = try await client.realPath(".")
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop() {
        transferTask?.cancel()
        client?.close()
        client = nil
        try? FileManager.default.removeItem(at: downloads)
    }

    func list(_ directory: String) async throws -> [SFTPEntry] {
        guard let client else { throw SSHSessionError.notConnected }
        return try await client.list(directory)
    }

    /// Runs one operation; returns an error message, or nil if it worked.
    func run(_ operation: (SFTPClient) async throws -> Void) async -> String? {
        guard let client else { return SSHSessionError.notConnected.localizedDescription }
        do {
            try await operation(client)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func delete(_ entry: SFTPEntry) async -> String? {
        await run { client in
            if entry.kind == .directory {
                do {
                    try await client.removeDirectory(entry.path)
                } catch SFTPError.status(code: 4, _) {
                    throw FolderNotEmpty()
                }
            } else {
                try await client.removeFile(entry.path)
            }
        }
    }

    private struct FolderNotEmpty: LocalizedError {
        var errorDescription: String? { "The folder isn't empty. Delete what's in it first." }
    }

    /// Downloads a file (following a link) and shows it in Quick Look, which can also share
    /// or save it to Files. A link to a folder isn't followed here.
    func open(_ entry: SFTPEntry) async -> String? {
        guard let client, transfer == nil else { return nil }
        do {
            if entry.kind == .symlink, try await client.stat(entry.path).kind == .directory {
                return "“\(entry.name)” is a link to a folder. Open the folder it points to instead."
            }
            let folder = downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let local = folder.appendingPathComponent(entry.name)
            try await perform(Transfer(name: entry.name, isUpload: false, total: entry.size.map(Int64.init))) { progress in
                try await client.download(entry.path, to: local, progress: progress)
            }
            preview = local
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Uploads files picked in Files into `directory`, replacing any with the same name.
    func upload(_ urls: [URL], to directory: String) async -> String? {
        guard let client, transfer == nil else { return nil }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await perform(Transfer(name: url.lastPathComponent, isUpload: true)) { progress in
                    try await client.upload(from: url, to: SFTPClient.join(directory, url.lastPathComponent), progress: progress)
                }
            } catch is CancellationError {
                return nil
            } catch {
                return "Couldn't upload “\(url.lastPathComponent)”: \(error.localizedDescription)"
            }
        }
        return nil
    }

    func cancelTransfer() { transferTask?.cancel() }

    private func perform(_ initial: Transfer,
                         _ work: @escaping (@escaping @Sendable (Int64, Int64?) -> Void) async throws -> Void) async throws {
        transfer = initial
        defer { transfer = nil; transferTask = nil }
        let report: @Sendable (Int64, Int64?) -> Void = { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.transfer != nil else { return }
                self.transfer?.done = done
                if let total { self.transfer?.total = total }
            }
        }
        let task = Task { try await work(report) }
        transferTask = task
        try await task.value
    }
}
