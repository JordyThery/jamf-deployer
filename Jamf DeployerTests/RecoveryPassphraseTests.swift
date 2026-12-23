import Foundation
import Testing
@testable import Jamf_Deployer

/// A recovery passphrase typed on a new Mac is checked against the tenant's
/// local state before it's kept. Runs the built-in engine on a throwaway
/// state file: no tenant, no network, no Keychain.
@MainActor
@Suite("Recovery passphrase check")
struct RecoveryPassphraseTests {
    @Test("Only the passphrase the state was encrypted with opens it")
    func onlyTheRightPassphraseOpens() async throws {
        let fixture = DeployServiceGuardTests.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let stateURL = fixture.root.appending(path: "state/terraform.tfstate")
        try await fixture.service.pushLocalState(
            TenantDeployService.passphraseCheckState(), to: stateURL, passphrase: "correct horse battery")
        let before = try Data(contentsOf: stateURL)

        #expect(try await fixture.service.stateFileOpens(stateURL, passphrase: "correct horse battery"))
        #expect(try await fixture.service.stateFileOpens(stateURL, passphrase: "correct horse batery") == false)
        // the state itself is never touched by a check
        #expect(try Data(contentsOf: stateURL) == before)
    }
}
