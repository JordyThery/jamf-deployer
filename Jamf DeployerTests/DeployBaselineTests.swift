import Foundation
import Testing
import JTKit
import JamfDeployerCore
@testable import Jamf_Deployer

/// Deploy applies the plan that was previewed; a baseline edited since
/// (a teammate's "stop managing" synced in) makes it refuse instead of
/// clearing a removal the approved plan never included.
@Suite("Deploy after the baseline changed")
struct DeployBaselineTests {
    static func session(selections: [BlockSelection], removals: [BlockRemoval]) throws -> PreviewSession {
        var session = PreviewSession(planFileName: "plan.bin", summary: PreviewBuilder.build(
            plan: try JSONDecoder().decode(PlanFile.self, from: Data("{\"format_version\": \"1.2\"}".utf8)),
            diagnostics: [], blockNames: [:]),
            diagnostics: [], blockVersions: [:], createdAt: .now)
        session.previewedSelections = selections
        session.previewedRemovals = removals
        return session
    }

    @Test("A removal added after the preview is a changed baseline")
    func removalAddedSincePreview() throws {
        var tenant = Tenant(name: "Example", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        tenant.blockSelections = [BlockSelection(blockID: "categories")]
        let session = try Self.session(selections: tenant.blockSelections, removals: [])
        #expect(TenantDeployService.baselineChanged(since: session, current: tenant) == false)

        tenant.pendingRemovals = [BlockRemoval(blockID: "categories", keepInJamf: true)]
        #expect(TenantDeployService.baselineChanged(since: session, current: tenant))
    }

    @Test("A block added after the preview is a changed baseline")
    func blockAddedSincePreview() throws {
        var tenant = Tenant(name: "Example", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        let session = try Self.session(selections: [], removals: [])
        tenant.blockSelections = [BlockSelection(blockID: "categories")]
        #expect(TenantDeployService.baselineChanged(since: session, current: tenant))
    }
}
