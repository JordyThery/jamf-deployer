import Foundation
import Testing
@testable import Jamf_Deployer

/// What Quit asks while engine work runs (review of 2026-12-23).
@MainActor
@Suite("Quit during engine work")
struct QuitGuardTests {
    @Test("A deploy blocks Quit; a preview or check only asks; nothing running quits")
    func blockers() {
        let fixture = DeployServiceGuardTests.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = fixture.service
        #expect(service.quitBlocker == nil)

        let previewing = UUID()
        service.busyTenants.insert(previewing)
        guard case .reading = service.quitBlocker else { Issue.record("expected reading, got \(String(describing: service.quitBlocker))"); return }

        let deploying = UUID()
        service.phases[deploying] = .applying
        guard case .writing(let reason) = service.quitBlocker else { Issue.record("expected writing"); return }
        #expect(reason.hasPrefix("A deploy is running."))

        service.phases[deploying] = .idle
        service.busyTenants.remove(previewing)
        #expect(service.quitBlocker == nil)
    }

    @Test("Moving tenants to their own repository blocks Quit")
    func exportBlocks() {
        let fixture = DeployServiceGuardTests.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let service = fixture.service
        let exporting = UUID()
        service.busyTenants.insert(exporting)
        service.isPublishingExport = true
        guard case .writing = service.quitBlocker else {
            Issue.record("expected writing, got \(String(describing: service.quitBlocker))"); return
        }
        service.isPublishingExport = false
        guard case .reading = service.quitBlocker else { Issue.record("expected reading"); return }
    }
}
