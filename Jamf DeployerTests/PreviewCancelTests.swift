import Foundation
import Testing
@testable import Jamf_Deployer

/// Cancel pressed before the engine runs stops a preview at once, instead of
/// letting it plan on while the tenant stays busy. No engine runs.
@MainActor
@Suite("Cancel before the engine runs")
struct PreviewCancelTests {
    @Test("A cancelled preview stops before the engine starts and frees the tenant")
    func cancelledPreviewStops() async throws {
        let attempts = DeployServiceGuardTests.Attempts()
        let fixture = DeployServiceGuardTests.make(tools: .trap { attempts.record($0) })
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let tenant = DeployServiceGuardTests.tenant(managed: true)
        fixture.tenantStore.add(tenant)

        let preview = Task { try await fixture.service.preview(tenant: tenant) }
        preview.cancel()
        await #expect(throws: CancellationError.self) { _ = try await preview.value }
        // Only the store's own bookkeeping (git) ran; the engine never did.
        #expect(attempts.all.allSatisfy { $0 == .git })
        #expect(fixture.service.busyTenants.contains(tenant.id) == false)
    }
}
