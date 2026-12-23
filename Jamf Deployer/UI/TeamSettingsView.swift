import SwiftUI
import AppKit
import JTKit

/// Settings → Team: the safe switch into (and out of) a shared store.
///
/// A team space is a Git repository: tenant records, history and catalog
/// sources on its main branch, every tenant's encrypted deployment state on
/// a separate branch written by the state backend, which also locks a
/// tenant's state while an engineer previews, checks or deploys it.
struct TeamSettingsView: View {
    @Environment(TenantStore.self) private var tenantStore
    @Environment(CatalogSourceStore.self) private var catalogSources
    @Environment(TenantDeployService.self) private var deployService

    @State private var remoteURLField = ""
    @State private var passphraseField = ""
    @State private var newPassphrase = TeamPassphrase.generate()
    @State private var hasSavedPassphrase = false
    @State private var isCreating = false
    @State private var isWorking = false
    @State private var message: TeamMessage?
    @State private var isConfirmingLeave = false
    @State private var isShowingPassphrase = false
    /// Read from the Keychain when Show is clicked, not on every redraw.
    @State private var shownPassphrase = ""
    /// Read with `read()`: a Keychain that can't be read hides the entry
    /// field, so nothing is typed over a passphrase this Mac may hold.
    @State private var teamPassphrase = SecretPresence(reading: { try TeamPassphrase.item.read() })

    var body: some View {
        Section {
            if deployService.isTeamMode {
                teamModeControls
            } else {
                soloControls
            }
            if isWorking {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("In progress")
            }
            if let message {
                // a failure must not look like a success at a glance
                Label(message.text, systemImage: message.isError ? "xmark.octagon.fill" : "checkmark.circle")
                    .font(.caption)
                    .labelStyle(.tintedIcon(message.isError ? .red : .green))
                    .textSelection(.enabled)
            }
            if let syncMessage = deployService.syncMessage {
                Label(syncMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .labelStyle(.tintedIcon(.yellow))
            }
        } header: {
            Text("Team")
        } footer: {
            Text(deployService.isTeamMode
                ? "Tenant records, history and the list of catalog sources sync through the team space. Each tenant’s deployment state is stored encrypted on the repository’s \(StateBackendService.stateBranch) branch and locked while someone previews, checks or deploys it. Every engineer signs in to tenants with their own API client or account, kept in their own Keychain."
                : "A team space is a Git repository (for example on GitHub) that tenants, history and catalog sources sync through; each tenant’s deployment state is stored encrypted on a separate branch of it. Git authentication uses your existing git, gh or SSH setup. A full backup of this Mac’s store is made before anything changes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: message) { _, message in
            if let message { announce(message.text) }
        }
        .confirmationDialog(
            "Leave Team Mode?",
            isPresented: $isConfirmingLeave,
            titleVisibility: .visible
        ) {
            Button("Leave Team Mode", role: .destructive) { leave() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every tenant’s deployment state is copied back to this Mac and this Mac stops syncing. The team space itself is untouched.")
        }
    }

    // MARK: Team mode

    @ViewBuilder
    private var teamModeControls: some View {
        LabeledContent("Team space") {
            Text(deployService.teamRemoteURL ?? "—")
                .font(.callout.monospaced())
                .textSelection(.enabled)
        }
        if let lastSync = deployService.lastSync {
            LabeledContent("Last synced", value: lastSync.formatted(.relative(presentation: .named)))
        }
        HStack {
            Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { sync() }
            Button("Leave Team Mode…", role: .destructive) { isConfirmingLeave = true }
                // it rewrites the store under a running engine
                .disabled(deployService.isEngineWorkRunning)
        }
        .disabled(isWorking)
        if deployService.isEngineWorkRunning {
            Text(Self.engineWorkNote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        switch teamPassphrase {
        case .stored:
            LabeledContent("Team passphrase") {
                HStack {
                    if isShowingPassphrase {
                        Text(shownPassphrase)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Button("Copy") {
                            SecretPasteboard.copy(shownPassphrase)
                        }
                        .controlSize(.small)
                        .accessibilityLabel("Copy Team Passphrase")
                        .accessibilityIdentifier("Copy")
                    }
                    Button(isShowingPassphrase ? "Hide" : "Show") { togglePassphrase() }
                        .controlSize(.small)
                        .help("Shows the passphrase to share with an engineer joining the team space")
                }
            }
        case .unreadable(let error):
            LabeledContent("Team passphrase") {
                Label("Saved on this Mac, but it can’t be read right now. \(error)", systemImage: "lock.fill")
                    .font(.caption)
                    .labelStyle(.tintedIcon(.orange))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Try Again") {
                teamPassphrase = SecretPresence(reading: { try TeamPassphrase.item.read() })
            }
            .controlSize(.small)
        case .none:
            passphraseEntry(prompt: "This Mac needs the team passphrase to read the team’s deployment state. Ask a teammate for it.")
        }
    }

    // MARK: Solo

    @ViewBuilder
    private var soloControls: some View {
        TextField(
            "Repository URL",
            text: $remoteURLField,
            prompt: Text("https://github.com/org/jamf-deployer-space.git")
        )
        .font(.callout.monospaced())
        if isCreating {
            VStack(alignment: .leading, spacing: 6) {
                Text("Team passphrase")
                    .font(.callout.bold())
                Text("It encrypts every tenant’s deployment state in the team space. Save it in your team’s password manager now: engineers enter it when they join, and without it the state can’t be read.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(newPassphrase)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Button("Copy") {
                        SecretPasteboard.copy(newPassphrase)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Copy Team Passphrase")
                    .accessibilityIdentifier("Copy")
                }
                Toggle("I saved the team passphrase", isOn: $hasSavedPassphrase)
                    .toggleStyle(.checkbox)
                HStack {
                    Button("Cancel") { isCreating = false }
                    Button("Create Team Space") { createTeamSpace() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!hasSavedPassphrase || isWorking || deployService.isEngineWorkRunning)
                }
            }
        } else {
            SecureField("Team passphrase", text: $passphraseField, prompt: Text("Needed to join"))
            HStack {
                Button("Create Team Space…") {
                    newPassphrase = TeamPassphrase.generate()
                    hasSavedPassphrase = false
                    isCreating = true
                }
                .help("Publishes this Mac’s tenants to an empty repository as a new team space")
                Button("Join Team Space") { joinTeamSpace() }
                    .help("Clones an existing team space with its team passphrase; this Mac’s current tenants are imported into it")
                    .disabled(passphraseField.isEmpty)
            }
            // both swap or rewrite the store: never under a running engine
            .disabled(remoteURLField.isEmpty || isWorking || !GitStoreService.isGitAvailable
                      || deployService.isEngineWorkRunning)
            if deployService.isEngineWorkRunning {
                Text(Self.engineWorkNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !GitStoreService.isGitAvailable {
                Text("Team spaces need Git. Install the Xcode Command Line Tools (xcode-select --install), then reopen Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func passphraseEntry(prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(prompt, systemImage: "key.fill")
                .font(.caption)
                .labelStyle(.tintedIcon(.orange))
            HStack {
                SecureField("Team passphrase", text: $passphraseField)
                Button("Save") { savePassphrase() }
                    .disabled(passphraseField.isEmpty || isWorking)
            }
        }
    }

    static let engineWorkNote = "Available when the preview, check, deploy or state move that’s running has finished."

    // MARK: Actions

    /// Shows the passphrase read from the Keychain, or says it can't be read.
    private func togglePassphrase() {
        guard !isShowingPassphrase else {
            isShowingPassphrase = false
            shownPassphrase = ""
            return
        }
        do {
            shownPassphrase = try TeamPassphrase.item.read() ?? ""
            isShowingPassphrase = true
        } catch {
            message = .failure(error.localizedDescription)
        }
    }

    private func sync() {
        isWorking = true
        Task {
            await deployService.syncTeamState()
            isWorking = false
        }
    }

    private func savePassphrase() {
        let passphrase = passphraseField.trimmingCharacters(in: .whitespacesAndNewlines)
        // Read again right before saving: never save over (or delete) a
        // passphrase this Mac already holds or can't read right now.
        let presence = SecretPresence(reading: { try TeamPassphrase.item.read() })
        guard presence == .none else {
            teamPassphrase = presence
            message = presence == .stored ? .success("This Mac already has the team passphrase; it was left as it is.") : nil
            return
        }
        isWorking = true
        Task {
            defer { isWorking = false }
            guard TeamPassphrase.item.save(passphrase) else {
                message = .failure("The Keychain refused to save the secret, so the team passphrase wasn’t saved.")
                return
            }
            do {
                if try await deployService.checkTeamPassphrase() {
                    teamPassphrase = .stored
                    passphraseField = ""
                    message = .success("Team passphrase saved.")
                } else {
                    TeamPassphrase.item.delete()
                    message = .failure(Self.describe(TeamError.wrongPassphrase))
                }
            } catch {
                TeamPassphrase.item.delete()
                message = .failure("The passphrase couldn’t be checked: \(Self.describe(error))")
            }
        }
    }

    /// Publishes this store as a new team space (after a local backup) and
    /// moves every tenant's deployment state into it. If any step after
    /// publishing fails, this Mac goes back to working alone, unchanged.
    private func createTeamSpace() {
        let remote = remoteURLField.trimmingCharacters(in: .whitespaces)
        isWorking = true
        message = nil
        Task {
            defer { isWorking = false }
            do {
                try await Self.backUpStore(deployService.storeURL)
                try await deployService.gitStore.ensureRepo()
                _ = try await deployService.commitStore(message: "Prepare team space")
                do {
                    try await deployService.gitStore.attachRemote(remote)
                } catch {
                    try? await deployService.gitStore.detachRemote()
                    throw TeamError.repositoryNotEmpty
                }
                do {
                    try await deployService.gitStore.ensureStateBranch()
                    guard TeamPassphrase.item.save(newPassphrase) else { throw TeamError.keychain }
                    await deployService.syncTeamState()
                    try await deployService.ensurePassphraseCheck(replacing: true)
                    try await deployService.moveStateToTeam(tenants: tenantStore.tenants)
                    _ = try await deployService.commitStore(message: "Create team space")
                    try await deployService.gitStore.pushRebasing()
                } catch {
                    // Local state is only retired once everything succeeded.
                    try? await deployService.gitStore.detachRemote()
                    TeamPassphrase.item.delete()
                    await deployService.syncTeamState()
                    throw TeamError.createFailed(Self.describe(error))
                }
                deployService.retireLocalState(of: tenantStore.tenants)
                teamPassphrase = .stored
                isCreating = false
                message = .success("Team space created. Engineers join with the same URL and the team passphrase.")
            } catch {
                message = .failure(Self.describe(error))
            }
        }
    }

    /// Clones an existing team space and brings this Mac's tenants into it.
    /// If any step after the clone fails, this Mac's own store comes back.
    private func joinTeamSpace() {
        let remote = remoteURLField.trimmingCharacters(in: .whitespaces)
        let passphrase = passphraseField.trimmingCharacters(in: .whitespacesAndNewlines)
        isWorking = true
        message = nil
        Task {
            defer { isWorking = false }
            do {
                let store = deployService.storeURL
                try await Self.backUpStore(store)
                let imported: Set<UUID>
                do {
                    let tools = deployService.tools
                    imported = try await Task.detached { try Self.join(remote: remote, store: store, tools: tools) }.value
                } catch {
                    // The swap can fail after the store moved aside.
                    let failure = await Self.restoreAfterFailedJoin(store, reason: Self.describe(error))
                    tenantStore.reload()
                    catalogSources.reload()
                    throw failure
                }
                do {
                    tenantStore.reload()
                    catalogSources.reload()
                    try await deployService.gitStore.ensureRepo()
                    guard TeamPassphrase.item.save(passphrase) else { throw TeamError.keychain }
                    // Nothing is committed or pushed until the passphrase is
                    // verified and the state moved: a join that fails before
                    // then leaves the team space as it was.
                    try await deployService.refreshTeamMode()
                    try await deployService.gitStore.ensureStateBranch()
                    guard try await deployService.checkTeamPassphrase() else { throw TeamError.wrongPassphrase }
                    // a tenant whose state the team already has keeps the team's
                    let teamHasState = try await deployService.gitStore.teamStateContents().tenantIDs
                    let importedTenants = tenantStore.tenants.filter { imported.contains($0.id) && !teamHasState.contains($0.id) }
                    try await deployService.moveStateToTeam(tenants: importedTenants)
                    if !imported.isEmpty {
                        _ = try await deployService.commitStore(
                            message: "Import \(imported.count) tenant\(imported.count == 1 ? "" : "s") from a joining Mac")
                        try await deployService.gitStore.pushRebasing()
                    }
                    deployService.retireLocalState(of: importedTenants)
                } catch {
                    TeamPassphrase.item.delete()
                    let failure = await Self.restoreAfterFailedJoin(store, reason: Self.describe(error))
                    tenantStore.reload()
                    catalogSources.reload()
                    await deployService.syncTeamState()
                    throw failure
                }
                teamPassphrase = .stored
                passphraseField = ""
                message = .success(imported.isEmpty
                    ? "Joined the team space."
                    : "Joined the team space and imported \(imported.count) local tenant\(imported.count == 1 ? "" : "s").")
            } catch {
                message = .failure(Self.describe(error))
            }
        }
    }

    private func leave() {
        isWorking = true
        message = nil
        Task {
            defer { isWorking = false }
            do {
                try await deployService.moveStateToLocal()
                try await deployService.gitStore.detachRemote()
                adoptEngineerClientIDs()
                _ = try? await deployService.commitStore(message: "Leave team space")
                await deployService.syncTeamState()
                TeamPassphrase.item.delete()
                teamPassphrase = .none
                isShowingPassphrase = false
                message = .success("Left Team Mode — everything stays on this Mac. Save a new recovery sheet for each tenant before its next deploy.")
            } catch {
                message = .failure(Self.describe(error))
            }
        }
    }

    /// Working alone, this Mac's own API client or account becomes the one in
    /// each tenant's record.
    private func adoptEngineerClientIDs() {
        for tenant in tenantStore.tenants {
            let item = TenantSecrets(tenantID: tenant.id).engineerClientID
            guard let clientID = item.load() else { continue }
            var updated = tenant
            updated.clientID = clientID
            tenantStore.update(updated)
            item.delete()
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// The section's last result, shown as a success or a failure.
    struct TeamMessage: Equatable {
        let text: String
        let isError: Bool

        static func success(_ text: String) -> TeamMessage { TeamMessage(text: text, isError: false) }
        static func failure(_ text: String) -> TeamMessage { TeamMessage(text: text, isError: true) }
    }

    /// Puts this Mac's own store back after a join that failed. Only when
    /// that worked is this Mac unchanged; otherwise the error says where
    /// its own store and the backup are.
    static func restoreAfterFailedJoin(_ store: URL, reason: String) async -> TeamError {
        do {
            try await Task.detached { try Self.restoreReplacedStore(store) }.value
            return .joinFailed(reason)
        } catch {
            return .restoreFailed(reason, restoreReason: describe(error),
                                  folder: store.deletingLastPathComponent().path)
        }
    }

    /// Zips the whole store (the one the app runs on) before any conversion,
    /// so the store as it was can always be restored.
    nonisolated static func backUpStore(_ store: URL) async throws {
        try await Task.detached {
            guard FileManager.default.fileExists(atPath: store.path) else { return }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let backup = store.deletingLastPathComponent()
                .appending(path: "store-backup-\(formatter.string(from: .now)).zip")
            let ditto = Process()
            ditto.standardInput = FileHandle.nullDevice
            ditto.executableURL = URL(filePath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--sequesterRsrc", store.path, backup.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { throw TeamError.backupFailed }
        }.value
    }

    nonisolated enum TeamError: LocalizedError {
        case backupFailed
        case repositoryNotEmpty
        case keychain
        case wrongPassphrase
        case createFailed(String)
        case joinFailed(String)
        case restoreFailed(String, restoreReason: String, folder: String)

        var errorDescription: String? {
            switch self {
            case .backupFailed:
                "The store couldn’t be backed up, so nothing was changed. Check the free disk space and try again."
            case .repositoryNotEmpty:
                "The repository couldn’t be used: it already has content, or Git couldn’t push to it. Use an empty repository you can push to, or join the team space instead."
            case .keychain:
                "The Keychain refused to save the secret."
            case .wrongPassphrase:
                "That passphrase doesn’t open the team’s deployment state. Check it with a teammate."
            case .createFailed(let reason):
                "The team space couldn’t be created: \(reason) This Mac is unchanged. The repository may hold a partial copy now, so empty it before trying again."
            case .joinFailed(let reason):
                "\(reason) This Mac is unchanged; join again when that is resolved."
            case .restoreFailed(let reason, let restoreReason, let folder):
                "\(reason) This Mac’s own store couldn’t be put back (\(restoreReason)), so the app may now show a partly joined team space. Your own store is in the “store-replaced” folder in \(folder), next to a full backup (store-backup-….zip). Quit Jamf Deployer, then move “store-replaced” back to “store”, or unzip the backup there."
            }
        }
    }

    /// Puts this Mac's own store back after a join that did not finish.
    nonisolated static func restoreReplacedStore(_ store: URL) throws {
        let fileManager = FileManager.default
        let retired = store.deletingLastPathComponent().appending(path: "store-replaced")
        // No retired copy means the swap never happened: leave the store be.
        guard fileManager.fileExists(atPath: retired.path) else { return }
        try? fileManager.removeItem(at: store)
        try fileManager.moveItem(at: retired, to: store)
    }

    /// Clone to a fresh folder, swap stores, import local tenants. Returns
    /// the imported tenants' IDs.
    nonisolated static func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    nonisolated static func join(remote: String, store: URL, tools: ToolDoorway) throws -> Set<UUID> {
        guard !RepositoryPublisher.hasCredentials(remote) else { throw GitStoreService.GitError.remoteHasCredentials }
        let fileManager = FileManager.default
        let fresh = store.deletingLastPathComponent().appending(path: "store-joining")
        try? fileManager.removeItem(at: fresh)

        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let clone = try tools.process(.git, executable: URL(filePath: "/usr/bin/git"),
                                      arguments: ["clone", "--branch", "main", "--", remote, fresh.path],
                                      environment: environment)
        clone.standardInput = FileHandle.nullDevice
        let output = Pipe()
        clone.standardOutput = output
        clone.standardError = output
        try clone.run()
        let log = output.fileHandleForReading.readDataToEndOfFile()
        clone.waitUntilExit()
        guard clone.terminationStatus == 0 else {
            throw GitStoreService.GitError.commandFailed("clone", output: String(decoding: log, as: UTF8.self))
        }
        guard fileManager.fileExists(atPath: fresh.appending(path: "store.json").path) else {
            try? fileManager.removeItem(at: fresh)
            throw GitStoreService.GitError.commandFailed("clone", output: "The repository isn’t a Jamf Deployer team space (store.json missing).")
        }

        // Import local tenants the team space doesn't know yet.
        var imported: Set<UUID> = []
        let localTenants = store.appending(path: "tenants")
        let freshTenants = fresh.appending(path: "tenants")
        try? fileManager.createDirectory(at: freshTenants, withIntermediateDirectories: true)
        for folder in (try? fileManager.contentsOfDirectory(at: localTenants, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            let destination = freshTenants.appending(path: folder.lastPathComponent)
            guard !fileManager.fileExists(atPath: destination.path) else {
                // The team already has the record, but not this Mac's state
                // (state is never committed): an earlier join may have published
                // the record and failed before the state moved. The state comes
                // along, and moves when the state branch has none for it.
                let state = folder.appending(path: "state/terraform.tfstate")
                let target = destination.appending(path: "state/terraform.tfstate")
                if Self.fileSize(state) > 0, !fileManager.fileExists(atPath: target.path) {
                    try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.copyItem(at: state, to: target)
                    imported.insert(id)
                }
                continue
            }
            try fileManager.copyItem(at: folder, to: destination)
            imported.insert(id)
        }

        // Swap stores (the zip backup already exists).
        let retired = store.deletingLastPathComponent().appending(path: "store-replaced")
        try? fileManager.removeItem(at: retired)
        if fileManager.fileExists(atPath: store.path) {
            try fileManager.moveItem(at: store, to: retired)
        } else {
            // A marker, so a failed join knows the swap happened and
            // restores "no store" rather than keeping a half-joined one.
            try fileManager.createDirectory(at: retired, withIntermediateDirectories: true)
        }
        try fileManager.moveItem(at: fresh, to: store)
        return imported
    }
}
