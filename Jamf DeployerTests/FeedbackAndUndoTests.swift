import Foundation
import Testing
import JTKit
import JamfDeployerCore
@testable import Jamf_Deployer

/// What the window tells the user when something didn't work, and Undo for
/// baseline changes. No Keychain, network or engine.
@MainActor
@Suite("Feedback and Undo")
struct FeedbackAndUndoTests {
    private func makeStore(_ name: String) -> (TenantStore, URL) {
        let root = TestGit.folder(name)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (TenantStore(rootURL: root), root)
    }

    private func tenant(_ name: String = "Lab") -> Tenant {
        Tenant(name: name, region: .us, clientID: "client", environmentID: "env", isProduction: false)
    }

    // MARK: A tenant record that couldn't be written

    @Test("A failed write is kept for the window, and Try Again clears it once the write works")
    func saveFailureIsReportedAndCleared() throws {
        let (store, root) = makeStore("save-failure")
        defer { try? FileManager.default.removeItem(at: root) }
        var lab = tenant()
        store.add(lab)
        #expect(store.saveFailure == nil)

        // a folder where tenant.json belongs: the write fails
        let record = store.recordURL(for: lab.id)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        lab.namePrefix = "JD - Lab - "
        store.update(lab)
        let failure = try #require(store.saveFailure)
        #expect(failure.tenantID == lab.id)
        #expect(failure.tenantName == "Lab")
        #expect(!failure.reason.isEmpty)

        try FileManager.default.removeItem(at: record)
        store.retryFailedSave()
        #expect(store.saveFailure == nil)
        let saved = try JSONFile.load(Tenant.self, from: record)
        #expect(saved.namePrefix == "JD - Lab - ")
    }

    @Test("Another tenant's good save doesn't hide a failure")
    func otherTenantKeepsTheFailure() throws {
        let (store, root) = makeStore("save-failure-other")
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = tenant("Lab")
        let prod = tenant("Prod")
        store.add(lab)
        store.add(prod)
        let record = store.recordURL(for: lab.id)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        store.update(lab)
        store.update(prod)
        #expect(store.saveFailure?.tenantID == lab.id)
    }

    // MARK: Undo for baseline changes

    @Test("Undo puts the selections back and keeps a later check; Redo makes the change again")
    func undoAndRedoBaselineChange() throws {
        let (store, root) = makeStore("undo")
        defer { try? FileManager.default.removeItem(at: root) }
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let lab = tenant()
        store.add(lab)

        var selected = lab
        selected.blockSelections = [BlockSelection(blockID: "categories")]
        undoManager.beginUndoGrouping()
        store.updateBaseline(selected, undoManager: undoManager, actionName: "Select Categories")
        undoManager.endUndoGrouping()
        #expect(undoManager.undoActionName == "Select Categories")

        // a check finishes in between: Undo must keep it
        var checked = try #require(store.tenant(id: lab.id))
        checked.lastDriftCheck = Date(timeIntervalSince1970: 1_000)
        store.update(checked)

        undoManager.undo()
        let undone = try #require(store.tenant(id: lab.id))
        #expect(undone.blockSelections.isEmpty)
        #expect(undone.lastDriftCheck == Date(timeIntervalSince1970: 1_000))

        undoManager.redo()
        #expect(store.tenant(id: lab.id)?.blockSelections.map(\.blockID) == ["categories"])
    }

    @Test("After a deploy, Undo leaves the baseline alone")
    func undoAfterDeployDoesNothing() throws {
        let (store, root) = makeStore("undo-deploy")
        defer { try? FileManager.default.removeItem(at: root) }
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        var lab = tenant()
        lab.blockSelections = [BlockSelection(blockID: "categories")]
        lab.deployedBlockVersions = ["categories": "1.0.0"]
        store.add(lab)

        var removed = lab
        removed.blockSelections = []
        removed.pendingRemovals = [BlockRemoval(blockID: "categories", keepInJamf: false)]
        undoManager.beginUndoGrouping()
        store.updateBaseline(removed, undoManager: undoManager, actionName: "Remove Categories")
        undoManager.endUndoGrouping()

        // the deploy ran the removal
        var deployed = try #require(store.tenant(id: lab.id))
        deployed.pendingRemovals = []
        deployed.deployedBlockVersions = [:]
        store.update(deployed)

        undoManager.undo()
        let after = try #require(store.tenant(id: lab.id))
        #expect(after.blockSelections.isEmpty)
        #expect(after.pendingRemovals.isEmpty)
    }

    // MARK: Day 0

    @Test("A refused read says the role can't read it, not that the step isn't set up")
    func day0RefusedRead() {
        for status in [401, 403] {
            guard case .unknown(let detail) = Day0Service.refused(status) else {
                Issue.record("HTTP \(status) wasn't treated as refused")
                continue
            }
            #expect(detail.contains("can’t read"))
            #expect(detail.contains("\(status)"))
        }
        #expect(Day0Service.refused(200) == nil)
        #expect(Day0Service.refused(404) == nil)
    }

    @Test("Couldn’t check gives the reason")
    func day0CouldNotCheckGivesReason() {
        struct Offline: LocalizedError { var errorDescription: String? { "The network is offline." } }
        #expect(Day0Service.couldNotCheck(Offline()) == .unknown(detail: "Couldn’t check: The network is offline."))
    }

    // MARK: Team Mode join

    @Test("A failed join whose store came back says this Mac is unchanged")
    func failedJoinRestored() async throws {
        let root = TestGit.folder("join-restored")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appending(path: "store")
        let replaced = root.appending(path: "store-replaced")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: replaced.appending(path: "marker"))

        let error = await TeamSettingsView.restoreAfterFailedJoin(store, reason: "The clone failed.")
        #expect(error.errorDescription?.contains("This Mac is unchanged") == true)
        #expect(FileManager.default.fileExists(atPath: store.appending(path: "marker").path))
    }

    @Test("A failed join whose store couldn't come back says where it is")
    func failedJoinNotRestored() async throws {
        let root = TestGit.folder("join-not-restored")
        let parent = root.appending(path: "Jamf Deployer")
        let store = parent.appending(path: "store")
        let replaced = parent.appending(path: "store-replaced")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: replaced, withIntermediateDirectories: true)
        // a folder that can't be changed: the move back fails
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
            try? FileManager.default.removeItem(at: root)
        }

        let error = await TeamSettingsView.restoreAfterFailedJoin(store, reason: "The clone failed.")
        let message = try #require(error.errorDescription)
        #expect(!message.contains("This Mac is unchanged"))
        #expect(message.contains("store-replaced"))
        #expect(message.contains(parent.path))
    }
}
