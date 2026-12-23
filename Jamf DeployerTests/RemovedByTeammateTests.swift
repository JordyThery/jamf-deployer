import Foundation
import Testing
import JTKit
@testable import Jamf_Deployer

/// A tenant a teammate removed: once a sync takes its record away, this Mac
/// forgets its sign-in secrets. The Keychain isn't touched here.
@MainActor
@Suite("Tenant removed by a teammate")
struct RemovedByTeammateTests {
    @Test("A record gone after a reload is forgotten; an unreadable one isn't")
    func goneRecordIsForgotten() throws {
        let root = TestGit.folder("removed")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TenantStore(rootURL: root)
        var forgotten: [UUID] = []
        store.forgetRemoved = { forgotten.append($0) }
        let gone = Tenant(name: "Gone", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        let broken = Tenant(name: "Broken", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        let kept = Tenant(name: "Kept", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        [gone, broken, kept].forEach(store.add)

        // what a pull does: the teammate's removal deletes the record
        try FileManager.default.removeItem(at: store.recordURL(for: gone.id))
        try Data("not json".utf8).write(to: store.recordURL(for: broken.id))

        #expect(store.reload() == [gone.id])
        #expect(forgotten == [gone.id])
        #expect(store.tenant(id: kept.id) != nil)
    }
}
