import Foundation
import Testing
@testable import Jamf_Deployer

/// Join Team Space after an earlier join published a tenant's record but
/// not its state. Local throwaway repositories only.
@Suite("Join Team Space: a retry brings the state along")
struct JoinRetryTests {
    @Test("A record the team already has gets this Mac's state, which then moves")
    func recordWithoutState() throws {
        let root = TestGit.folder("join-retry")
        defer { try? FileManager.default.removeItem(at: root) }
        let withState = UUID()
        let withoutState = UUID()

        // The team space holds both records (state is never committed).
        let seed = root.appending(path: "seed")
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try TestGit.run(["init", "--initial-branch", "main"], in: seed)
        try TestGit.write("{}", to: "store.json", in: seed)
        for id in [withState, withoutState] {
            try TestGit.write(#"{"name":"Example"}"#, to: "tenants/\(id.uuidString)/tenant.json", in: seed)
        }
        try TestGit.run(["add", "-A"], in: seed)
        try TestGit.run(["commit", "-q", "-m", "seed"], in: seed)
        let remote = root.appending(path: "remote.git")
        try TestGit.run(["clone", "-q", "--bare", seed.path, remote.path], in: root)

        // This Mac's store: the same two tenants, one with state.
        let store = root.appending(path: "store")
        for id in [withState, withoutState] {
            try TestGit.write(#"{"name":"Example"}"#, to: "tenants/\(id.uuidString)/tenant.json", in: store)
        }
        let stateText = #"{"version":4,"resources":[{"type":"x"}]}"#
        try TestGit.write(stateText, to: "tenants/\(withState.uuidString)/state/terraform.tfstate", in: store)

        let imported = try TeamSettingsView.join(remote: remote.path, store: store, tools: .real(isDemoOn: { false }))

        #expect(imported == [withState])
        let copied = store.appending(path: "tenants/\(withState.uuidString)/state/terraform.tfstate")
        #expect((try? String(contentsOf: copied, encoding: .utf8)) == stateText)
    }
}
