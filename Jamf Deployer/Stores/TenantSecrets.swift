import Foundation
import JTKit
import os

/// One of the app's Keychain items, read and written through JTKit's
/// `KeychainSecretStore`. New items are created "when unlocked" without a
/// label, as the app always created them, so every existing item keeps
/// being found under the same service and account.
///
/// Saving an empty value deletes the item. Every save or delete of a
/// tenant's item (account = tenant UUID) drops that tenant's API client, so
/// the next request signs in with what is saved now.
///
/// A demo tenant's items (account in JTKit's fake range) never reach the
/// Keychain: they live in `DemoSecretVault` for the launch.
nonisolated struct KeychainItem: Sendable {
    let service: String
    let account: String

    init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    private var store: KeychainSecretStore {
        KeychainSecretStore(service: service, accessibility: .whenUnlocked)
    }

    /// The value, nil when none is stored.
    /// - Throws: `SecretStoreError` when the Keychain may hold one but can't
    ///   read it (locked, access refused): never treat that as "no secret".
    func read() throws -> String? {
        #if DEBUG
        if Self.unreadableForTests.withLock({ $0.contains(cacheKey) }) {
            throw SecretStoreError(status: -25308) // errSecInteractionNotAllowed: a locked Keychain
        }
        #endif
        if isCached, let cached = Self.cache.withLock({ $0[cacheKey] }) { return cached }
        let value: String?
        if DemoSecretVault.keepsInMemory(account: account) {
            value = DemoSecretVault.load(service: service, account: account)
        } else {
            value = try store.readSecret(for: account)
        }
        if isCached { Self.cache.withLock { $0[cacheKey] = .some(value) } }
        return value
    }

    /// The value an action needs, like JTKit's `requiredSecret`.
    /// - Throws: `MissingValue` with `missing` when none is stored (or it is
    ///   empty), `SecretStoreError` when the Keychain can't read it.
    func required(missing: String) throws -> String {
        guard let value = try read(), !value.isEmpty else { throw MissingValue(message: missing) }
        return value
    }

    /// No value is stored; the message says what to enter, and where.
    struct MissingValue: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// Nil also when the Keychain can't be read. Only for screens that
    /// show whether something is saved; signing in and engine runs use
    /// `read()`, so a Keychain that can't be read is reported as such.
    func load() -> String? {
        try? read()
    }

    #if DEBUG
    /// Items that read as a locked Keychain would, for tests; one item at
    /// a time, so tests running alongside are unaffected.
    private static let unreadableForTests = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    func setUnreadableForTests(_ unreadable: Bool) {
        Self.unreadableForTests.withLock {
            if unreadable { $0.insert(cacheKey) } else { $0.remove(cacheKey) }
        }
    }

    /// Items whose `deleteOrThrow()` is refused as a locked Keychain's
    /// would be, for tests; one item at a time.
    private static let undeletableForTests = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    func setUndeletableForTests(_ undeletable: Bool) {
        Self.undeletableForTests.withLock {
            if undeletable { $0.insert(cacheKey) } else { $0.remove(cacheKey) }
        }
    }
    #endif

    // MARK: Read cache

    /// Items read on every redraw and every API client lookup (the
    /// engineer's own client ID): kept in memory after the first read, and
    /// updated on every save or delete through this type.
    static let cachedServices: Set<String> = [TenantSecrets.service(purpose: "engineer-client-id")]
    private static let cache = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])

    private var isCached: Bool { Self.cachedServices.contains(service) }
    private var cacheKey: String { "\(service)|\(account)" }

    private func remember(_ value: String?) {
        guard isCached else { return }
        Self.cache.withLock { $0[cacheKey] = .some(value) }
    }

    /// Saves the value, replacing any existing one; an empty value deletes
    /// the item (and counts as saved, as before).
    @discardableResult
    func save(_ value: String) -> Bool {
        guard !value.isEmpty else {
            delete()
            return true
        }
        if DemoSecretVault.keepsInMemory(account: account) {
            DemoSecretVault.save(value, service: service, account: account)
            remember(value)
            TenantClients.shared.secretChanged(account: account)
            return true
        }
        let saved = store.setSecret(value, for: account)
        // A failed write leaves whatever the Keychain holds: read it again next time.
        if saved { remember(value) } else if isCached { Self.cache.withLock { $0[cacheKey] = nil } }
        TenantClients.shared.secretChanged(account: account)
        return saved
    }

    func delete() {
        if DemoSecretVault.keepsInMemory(account: account) {
            DemoSecretVault.save(nil, service: service, account: account)
        } else {
            store.setSecret(nil, for: account)
        }
        remember(nil)
        TenantClients.shared.secretChanged(account: account)
    }

    /// Like `delete()`, but a delete the Keychain refuses (locked, access
    /// refused) throws `SecretWriteError`. An item that isn't there counts
    /// as deleted.
    func deleteOrThrow() throws {
        #if DEBUG
        if Self.undeletableForTests.withLock({ $0.contains(cacheKey) }) {
            throw SecretWriteError(status: -25308) // errSecInteractionNotAllowed: a locked Keychain
        }
        #endif
        if DemoSecretVault.keepsInMemory(account: account) {
            DemoSecretVault.save(nil, service: service, account: account)
        } else {
            do {
                try store.writeSecret(nil, for: account)
            } catch {
                // the item may still be there: read it again next time
                if isCached { Self.cache.withLock { $0[cacheKey] = nil } }
                throw error
            }
        }
        remember(nil)
        TenantClients.shared.secretChanged(account: account)
    }

    /// Like `deleteAll(service:accountPrefix:)`, but throws
    /// `SecretWriteError` when the Keychain refuses a lookup or a delete.
    static func deleteAllOrThrow(service: String, accountPrefix prefix: String) throws {
        if DemoSecretVault.keepsInMemory(account: prefix) {
            DemoSecretVault.deleteAll(service: service, accountPrefix: prefix)
            return
        }
        guard KeychainSecretStore(service: service, accessibility: .whenUnlocked).deleteSecrets(withAccountPrefix: prefix) else {
            throw SecretWriteError(status: nil)
        }
    }

    /// Deletes every item of `service` whose account starts with `prefix`.
    static func deleteAll(service: String, accountPrefix prefix: String) {
        if DemoSecretVault.keepsInMemory(account: prefix) {
            DemoSecretVault.deleteAll(service: service, accountPrefix: prefix)
            return
        }
        KeychainSecretStore(service: service, accessibility: .whenUnlocked).deleteSecrets(withAccountPrefix: prefix)
    }
}

/// The Keychain items belonging to one tenant. Service names follow the
/// `<bundle id>.<purpose>` convention; the account is the tenant's UUID.
nonisolated struct TenantSecrets: Sendable {
    private static let bundleID = "be.jordythery.jamf-deployer"
    let tenantID: UUID

    init(tenantID: UUID) {
        self.tenantID = tenantID
    }

    var platformClientSecret: KeychainItem {
        item(purpose: "platform-client-secret")
    }

    var protectClientSecret: KeychainItem {
        item(purpose: "protect-client-secret")
    }

    /// This engineer's own client ID or username, when it differs from the
    /// one in the tenant record (Team Mode: each engineer signs in with
    /// their own API client or account).
    var engineerClientID: KeychainItem {
        item(purpose: "engineer-client-id")
    }

    /// Encrypts the tenant's deployment state (OpenTofu state). Losing it
    /// makes the state unreadable, so a recovery sheet is required before
    /// the first deploy.
    var statePassphrase: KeychainItem {
        item(purpose: "state-passphrase")
    }

    /// A secret block setting, stored per tenant + block + setting key.
    func blockSetting(blockID: String, key: String) -> KeychainItem {
        KeychainItem(
            service: "\(Self.bundleID).block-setting",
            account: "\(tenantID.uuidString).\(blockID).\(key)"
        )
    }

    /// Block ID under which the adopted configuration's sensitive values
    /// are stored. No block can have it: block IDs start with a letter or digit.
    static let adoptedBlockID = "_adopted"

    /// A sensitive value of the tenant's adopted configuration (one of the
    /// variables in `adopted/adopted_sensitive_variables.tf`).
    func adoptedVariable(_ name: String) -> KeychainItem {
        blockSetting(blockID: Self.adoptedBlockID, key: name)
    }

    /// Every item except the state passphrase (see `TenantStore.forgetCredentials`).
    func deleteCredentials() {
        platformClientSecret.delete()
        protectClientSecret.delete()
        engineerClientID.delete()
        KeychainItem.deleteAll(service: "\(Self.bundleID).block-setting", accountPrefix: "\(tenantID.uuidString).")
    }

    func deleteAll() {
        platformClientSecret.delete()
        protectClientSecret.delete()
        engineerClientID.delete()
        statePassphrase.delete()
        KeychainItem.deleteAll(service: "\(Self.bundleID).block-setting", accountPrefix: "\(tenantID.uuidString).")
    }

    /// Deletes every item of the tenant, for removing it, and stops at the
    /// first one the Keychain refuses (`DeletionRefused`), so the tenant
    /// can be kept and removed again later. Items deleted before the
    /// refusal stay deleted. The state passphrase goes last: a kept tenant
    /// never loses it to a refusal of another item.
    func deleteAllOrThrow() throws {
        var deleted = [String]()
        func delete(_ name: String, _ deleting: () throws -> Void) throws {
            do {
                try deleting()
            } catch {
                throw DeletionRefused(item: name, status: (error as? SecretWriteError)?.status, alreadyDeleted: deleted)
            }
            deleted.append(name)
        }
        try delete("client secret or password") { try platformClientSecret.deleteOrThrow() }
        try delete("Jamf Protect client secret") { try protectClientSecret.deleteOrThrow() }
        try delete("own client ID or username") { try engineerClientID.deleteOrThrow() }
        try delete("secret block settings") {
            try KeychainItem.deleteAllOrThrow(service: "\(Self.bundleID).block-setting", accountPrefix: "\(tenantID.uuidString).")
        }
        try delete("state passphrase") { try statePassphrase.deleteOrThrow() }
    }

    /// Reads each of the tenant's items before anything else is removed (in
    /// Team Mode, its state in the team space): a Keychain that can't be
    /// read now (locked) would refuse the deletes too, so the removal stops
    /// before anything is lost (`DeletionRefused`, nothing deleted).
    func checkReadableForRemoval() throws {
        let items: [(String, KeychainItem)] = [
            ("client secret or password", platformClientSecret),
            ("Jamf Protect client secret", protectClientSecret),
            ("own client ID or username", engineerClientID),
            ("state passphrase", statePassphrase),
        ]
        for (name, item) in items {
            do {
                _ = try item.read()
            } catch {
                throw DeletionRefused(item: name, status: (error as? SecretStoreError)?.status,
                                      alreadyDeleted: [], whileReading: true)
            }
        }
    }

    /// The Keychain refused to delete (or, beforehand, to read) one of a
    /// tenant's items, so the tenant wasn't removed.
    struct DeletionRefused: LocalizedError, Equatable {
        /// e.g. "client secret or password".
        let item: String
        /// The Keychain's error code, when known.
        let status: OSStatus?
        /// The items deleted before the refusal; they stay deleted.
        let alreadyDeleted: [String]
        /// Refused while checking, before anything was deleted.
        var whileReading = false

        var errorDescription: String? {
            let code = status.map { " (error \($0))" } ?? ""
            if whileReading {
                return "The Keychain can’t read its \(item) right now\(code), so nothing was removed. If the Keychain is locked, unlock it, then remove the tenant again."
            }
            let deleted = alreadyDeleted.isEmpty ? ""
                : " Its \(alreadyDeleted.formatted(.list(type: .and))) \(alreadyDeleted.count == 1 ? "was" : "were") already deleted."
            return "The Keychain refused to delete its \(item)\(code).\(deleted) If the Keychain is locked, unlock it, then remove the tenant again."
        }
    }

    private func item(purpose: String) -> KeychainItem {
        KeychainItem(
            service: Self.service(purpose: purpose),
            account: tenantID.uuidString
        )
    }

    fileprivate static func service(purpose: String) -> String {
        "\(bundleID).\(purpose)"
    }

    /// The Keychain items Settings › Connections reads and writes: the same
    /// items as `platformClientSecret` and `protectClientSecret` (account =
    /// tenant UUID, created "when unlocked" without a label). A change made
    /// there drops the tenant's API client too.
    static var connectionSecrets: [ConnectionSecretKind: SecretLocation] {
        [
            .main: SecretLocation(store: ReportingSecretStore(base: KeychainSecretStore(
                service: service(purpose: "platform-client-secret"), accessibility: .whenUnlocked))),
            .protect: SecretLocation(store: ReportingSecretStore(base: KeychainSecretStore(
                service: service(purpose: "protect-client-secret"), accessibility: .whenUnlocked))),
        ]
    }
}

extension TenantSecrets {
    /// Settings › Connections in a sandbox run: the same items, kept in
    /// memory (`DemoSecretVault`) instead of the Keychain.
    static var sandboxConnectionSecrets: [ConnectionSecretKind: SecretLocation] {
        [
            .main: SecretLocation(store: VaultSecretStore(service: service(purpose: "platform-client-secret"))),
            .protect: SecretLocation(store: VaultSecretStore(service: service(purpose: "protect-client-secret"))),
        ]
    }
}

/// A secret store on the in-memory vault, for a sandbox run.
nonisolated struct VaultSecretStore: SecretStore {
    let service: String

    func secret(for account: String) -> String? {
        DemoSecretVault.load(service: service, account: account)
    }

    @discardableResult
    func setSecret(_ secret: String?, for account: String) -> Bool {
        DemoSecretVault.save(secret, service: service, account: account)
        TenantClients.shared.secretChanged(account: account)
        return true
    }
}

/// A secret store that tells the tenant clients about every change, so a
/// secret edited in Settings › Connections is used at the next request.
nonisolated struct ReportingSecretStore: SecretStore {
    let base: KeychainSecretStore
    var clients: TenantClients = .shared

    func secret(for account: String) -> String? {
        try? base.readSecret(for: account)
    }

    func readSecret(for account: String) throws -> String? {
        try base.readSecret(for: account)
    }

    @discardableResult
    func setSecret(_ secret: String?, for account: String) -> Bool {
        let saved = base.setSecret(secret, for: account)
        clients.secretChanged(account: account)
        return saved
    }
}

/// Whether a Keychain item holds a value, decided with `read()`: a
/// Keychain that can't be read counts as "stored, can't be read right
/// now", never as "none".
nonisolated enum SecretPresence: Equatable {
    case stored
    case none
    /// The Keychain's error, to show as it is.
    case unreadable(String)

    init(reading read: () throws -> String?) {
        do {
            self = try read() != nil ? .stored : .none
        } catch {
            self = .unreadable(error.localizedDescription)
        }
    }
}

/// The team space's passphrase: in Team Mode it encrypts every tenant
/// record. Shared once through the team's password manager and kept in each
/// engineer's Keychain.
nonisolated enum TeamPassphrase {
    static let item = KeychainItem(service: "be.jordythery.jamf-deployer.team", account: "state-passphrase")

    /// A new passphrase for a new team space.
    static func generate() -> String {
        Data((0..<24).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    }
}

nonisolated extension Tenant {
    /// The client ID or username this Mac signs in with.
    var engineerClientID: String {
        TenantSecrets(tenantID: id).engineerClientID.load() ?? clientID
    }
}
