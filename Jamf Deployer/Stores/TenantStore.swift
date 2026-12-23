import Foundation
import JTKit
import JamfDeployerCore
import os

/// Loads and saves tenants from
/// `~/Library/Application Support/Jamf Deployer/store/tenants/<id>/`.
/// Each tenant folder is a full workspace: tenant.json plus its generated
/// configuration, encrypted state, adopted objects and history.
@Observable
final class TenantStore {
    private(set) var tenants: [Tenant] = []
    /// tenant.json files that exist but could not be read, e.g. one written
    /// by a newer version. They are not listed and never written.
    private(set) var unreadableFiles: [URL] = []
    /// The last tenant.json write that failed, shown in the window until a
    /// save of that tenant works again: the list already shows the change.
    private(set) var saveFailure: SaveFailure?
    let rootURL: URL
    private let logger = Logger(subsystem: "be.jordythery.jamf-deployer", category: "TenantStore")

    enum Change { case added, updated }

    struct SaveFailure: Equatable {
        let tenantID: UUID
        let tenantName: String
        let reason: String
    }

    /// Hears of every record added or changed here (not of reloads), so the
    /// deploy service can record it in the store's history.
    @ObservationIgnored var onChange: ((Tenant, Change) -> Void)?

    /// The default store under Application Support; injectable for tests.
    init(rootURL: URL? = nil) {
        self.rootURL = rootURL ?? GitStoreService.storeURL.appending(path: "tenants")
        load()
    }

    /// What happens to a tenant a teammate removed, once a sync took its
    /// record away; replaceable in tests, which never touch the Keychain.
    @ObservationIgnored var forgetRemoved: (UUID) -> Void = TenantStore.forgetCredentials

    /// Re-reads every tenant from disk — used after a team-space sync. A
    /// tenant whose record is gone now (a teammate removed it) loses its
    /// sign-in secrets on this Mac (`forgetCredentials`). Returns those IDs.
    @discardableResult
    func reload() -> [UUID] {
        let before = tenants.map(\.id)
        // A tenants folder that can't be listed (the store moved aside
        // during a join, or gone) says nothing about removals: every record
        // would look gone, and every tenant would lose its secrets.
        guard load() else { return [] }
        // Gone means no record file at all: an unreadable one is kept.
        let removed = before.filter { !FileManager.default.fileExists(atPath: recordURL(for: $0).path) }
        removed.forEach(forgetRemoved)
        return removed
    }

    /// The sign-in secrets of a tenant that's no longer in the store: client
    /// secret or password, Protect secret, own client ID, secret block
    /// settings, and the cached client. The state passphrase and the
    /// tenant's folder stay: they're what opens this Mac's encrypted state
    /// backups, which may be the only copy left once the team space's state
    /// was deleted with the tenant.
    nonisolated static func forgetCredentials(of id: UUID) {
        TenantSecrets(tenantID: id).deleteCredentials()
        TenantClients.shared.drop(id)
    }

    func tenant(id: UUID) -> Tenant? {
        tenants.first { $0.id == id }
    }

    func workspaceURL(for tenant: Tenant) -> URL {
        rootURL.appending(path: tenant.id.uuidString)
    }

    func recordURL(for id: UUID) -> URL {
        rootURL.appending(path: id.uuidString).appending(path: "tenant.json")
    }

    /// Like `update`, but a failed write is thrown instead of only logged.
    func write(_ tenant: Tenant) throws {
        guard let index = tenants.firstIndex(where: { $0.id == tenant.id }) else { return }
        try JSONFile.save(tenant, to: recordURL(for: tenant.id))
        if saveFailure?.tenantID == tenant.id { saveFailure = nil }
        tenants[index] = tenant
        onChange?(tenant, .updated)
    }

    func add(_ tenant: Tenant) {
        tenants.append(tenant)
        createWorkspace(for: tenant)
        save(tenant)
        onChange?(tenant, .added)
    }

    func update(_ tenant: Tenant) {
        guard let index = tenants.firstIndex(where: { $0.id == tenant.id }) else { return }
        tenants[index] = tenant
        save(tenant)
        onChange?(tenant, .updated)
    }

    /// Removes the tenant from the app. Nothing in Jamf is touched; the
    /// caller is responsible for confirming with the user first. Its
    /// Keychain items are deleted first: when the Keychain refuses one, the
    /// tenant stays (`TenantSecrets.DeletionRefused`), so no item is left
    /// behind with no tenant it belongs to.
    func remove(_ tenant: Tenant) throws {
        try TenantSecrets(tenantID: tenant.id).deleteAllOrThrow()
        tenants.removeAll { $0.id == tenant.id }
        if saveFailure?.tenantID == tenant.id { saveFailure = nil }
        TenantClients.shared.drop(tenant.id)
        try? FileManager.default.removeItem(at: workspaceURL(for: tenant))
    }

    /// False when the tenants folder couldn't be listed; the list stays as it was.
    @discardableResult
    private func load() -> Bool {
        let fileManager = FileManager.default
        guard let folders = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil
        ) else { return false }

        var loaded: [Tenant] = []
        var unreadable: [URL] = []
        for folder in folders {
            let file = folder.appending(path: "tenant.json")
            guard fileManager.fileExists(atPath: file.path) else { continue }
            do {
                loaded.append(try JSONFile.load(Tenant.self, from: file))
            } catch {
                unreadable.append(file)
                logger.error("Could not read \(file.lastPathComponent, privacy: .private): \(error.localizedDescription, privacy: .private)")
            }
        }
        tenants = loaded.sorted { $0.createdAt < $1.createdAt }
        unreadableFiles = unreadable
        return true
    }

    /// Writes the failed tenant's current record again (Try Again).
    func retryFailedSave() {
        guard let failure = saveFailure else { return }
        guard let tenant = tenant(id: failure.tenantID) else {
            saveFailure = nil
            return
        }
        save(tenant)
    }

    private func save(_ tenant: Tenant) {
        let file = workspaceURL(for: tenant).appending(path: "tenant.json")
        do {
            try JSONFile.save(tenant, to: file)
            if saveFailure?.tenantID == tenant.id { saveFailure = nil }
        } catch {
            logger.error("Could not save tenant.json: \(error.localizedDescription, privacy: .private)")
            saveFailure = SaveFailure(tenantID: tenant.id, tenantName: tenant.name,
                                      reason: error.localizedDescription)
        }
    }

    private func createWorkspace(for tenant: Tenant) {
        let base = workspaceURL(for: tenant)
        for sub in ["generated", "state", "history", "exports"] {
            try? FileManager.default.createDirectory(
                at: base.appending(path: sub),
                withIntermediateDirectories: true
            )
        }
    }
}
