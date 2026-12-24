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

    @Test("Undo of a scope change keeps a setting typed and an app list picked later")
    func undoKeepsLaterSettings() throws {
        let (store, root) = makeStore("undo-later")
        defer { try? FileManager.default.removeItem(at: root) }
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        var lab = tenant()
        var apps = BlockSelection(blockID: "mac-app-store", settings: ["apps_json": "[]", "vpp_location_name": "Main"])
        apps.existingScope = ExistingObjectRef(id: "1", name: "All Macs")
        lab.blockSelections = [BlockSelection(blockID: "categories"), apps]
        store.add(lab)

        var scoped = lab
        scoped.blockSelections[1].existingScope = ExistingObjectRef(id: "7", name: "Pilot")
        undoManager.beginUndoGrouping()
        store.updateBaseline(scoped, undoManager: undoManager, actionName: "Change Scope of Mac App Store Apps")
        undoManager.endUndoGrouping()

        // later, without Undo steps of their own: an app list and a typed setting
        var later = try #require(store.tenant(id: lab.id))
        later.blockSelections[1].settings["apps_json"] = #"[{"adamId":"409183694"}]"#
        later.blockSelections[1].settings["vpp_location_name"] = "Branch"
        later.blockSelections[0].settings["prefix"] = "IT"
        store.update(later)

        undoManager.undo()
        let undone = try #require(store.tenant(id: lab.id))
        #expect(undone.blockSelections[1].existingScope?.name == "All Macs")
        #expect(undone.blockSelections[1].settings["apps_json"] == #"[{"adamId":"409183694"}]"#)
        #expect(undone.blockSelections[1].settings["vpp_location_name"] == "Branch")
        #expect(undone.blockSelections[0].settings["prefix"] == "IT")

        undoManager.redo()
        let redone = try #require(store.tenant(id: lab.id))
        #expect(redone.blockSelections[1].existingScope?.name == "Pilot")
        #expect(redone.blockSelections[1].settings["vpp_location_name"] == "Branch")
    }

    @Test("Undo of a selection removes only that block; Undo of a removal puts it back in its place")
    func undoSelectionAndRemoval() {
        var lab = tenant()
        lab.blockSelections = [BlockSelection(blockID: "a"), BlockSelection(blockID: "b"), BlockSelection(blockID: "c")]
        // the change removed b (deployed, so a pending removal)
        let change = BaselineChange(
            selectionsBefore: lab.blockSelections,
            selectionsAfter: [BlockSelection(blockID: "a"), BlockSelection(blockID: "c")],
            removalsBefore: [], removalsAfter: [BlockRemoval(blockID: "b", keepInJamf: true)])
        var current = lab
        current.blockSelections = [BlockSelection(blockID: "a", settings: ["x": "later"]), BlockSelection(blockID: "c"),
                                   BlockSelection(blockID: "d")]
        current.pendingRemovals = [BlockRemoval(blockID: "b", keepInJamf: true)]
        let undone = change.undone(current)
        #expect(undone.blockSelections.map(\.blockID) == ["a", "b", "c", "d"])
        #expect(undone.blockSelections[0].settings["x"] == "later")
        #expect(undone.pendingRemovals.isEmpty)
        let redone = change.redone(undone)
        #expect(redone.blockSelections.map(\.blockID) == ["a", "c", "d"])
        #expect(redone.pendingRemovals == [BlockRemoval(blockID: "b", keepInJamf: true)])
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

    @Test("Day 0 looks at every token, and an expired one needs attention")
    func day0Tokens() {
        let now = ISO8601DateFormatter().date(from: "2026-12-24T09:00:00Z")!
        let renewal = Day0Service.adeRenewal
        #expect(Day0Service.tokenState([], renewal: renewal, now: now) == nil)
        #expect(Day0Service.tokenState([(name: "Main", expiration: "2027-06-04"), (name: "Branch", expiration: nil)],
                                       renewal: renewal, now: now)
                == .done(detail: "“Main” connected, token expires 2027-06-04; “Branch” connected."))
        // the second one expired: not hidden behind the first
        #expect(Day0Service.tokenState([(name: "Main", expiration: "2027-06-04"), (name: "Branch", expiration: "2026-11-30")],
                                       renewal: renewal, now: now)
                == .pending(detail: "The token of “Branch” expired on 2026-11-30. \(renewal)"))
        // Apps and Books dates carry a time; a token is good through its own day
        #expect(Day0Service.tokenState([(name: "Store", expiration: "2026-12-24T00:00:00.000+0000")],
                                       renewal: Day0Service.vppRenewal, now: now)
                == .done(detail: "“Store” connected, token expires 2026-12-24."))
        #expect(Day0Service.tokenState([(name: "A", expiration: "2026-01-01"), (name: "B", expiration: "2026-02-01")],
                                       renewal: renewal, now: now)
                == .pending(detail: "Tokens expired: “A” on 2026-01-01, “B” on 2026-02-01. \(renewal)"))
    }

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
