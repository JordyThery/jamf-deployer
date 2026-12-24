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

    @Test("Preview names a missing or masked secret setting by its title, by its key only without one")
    func secretSettingsAreNamedByTitle() {
        let captured = TenantDeployService.secretSettingLabel(
            title: "“Password” in Blueprint “Wi-Fi Blueprint”", key: "secret_wi_fi_blueprint_password")
        #expect(captured == "“Password” in Blueprint “Wi-Fi Blueprint”")
        #expect(TenantDeployService.secretSettingLabel(title: "API token", key: "api_token") == "“API token”")
        #expect(TenantDeployService.secretSettingLabel(title: nil, key: "api_token") == "“api_token”")
        #expect(TenantDeployService.secretSettingLabel(title: "  ", key: "api_token") == "“api_token”")

        let missing = TenantDeployService.DeployError.missingSecretSetting(block: "jtktest-wifi", setting: captured)
        #expect(missing.errorDescription == "The “jtktest-wifi” block needs the secret setting “Password” in Blueprint “Wi-Fi Blueprint” on this Mac. Enter it in the block’s settings — secrets stay in each engineer’s Keychain.")
        let masked = TenantDeployService.DeployError.maskedSecretSetting(block: "jtktest-wifi", setting: captured)
        let maskedText = masked.errorDescription ?? ""
        #expect(maskedText.hasPrefix("The “jtktest-wifi” block’s secret setting “Password” in Blueprint “Wi-Fi Blueprint” holds only asterisks"))
        for text in [missing.errorDescription ?? "", maskedText] {
            #expect(!text.contains("secret_wi_fi_blueprint_password"))
        }
    }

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
        #expect(undoManager.undoMenuItemTitle == "Undo Change Scope of Mac App Store Apps")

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

    @Test("Redo brings a block back with the settings typed before Undo, after a selection, a preset and a removal")
    func redoKeepsTypedSettings() throws {
        let (store, root) = makeStore("undo-typed")
        defer { try? FileManager.default.removeItem(at: root) }
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let lab = tenant()
        store.add(lab)
        func step(_ updated: Tenant, _ name: String) {
            undoManager.beginUndoGrouping()
            store.updateBaseline(updated, undoManager: undoManager, actionName: name)
            undoManager.endUndoGrouping()
        }
        // typed settings have no Undo step of their own
        func type(_ key: String, _ value: String, in blockID: String) throws {
            var typed = try #require(store.tenant(id: lab.id))
            let index = try #require(typed.blockSelections.firstIndex { $0.blockID == blockID })
            typed.blockSelections[index].settings[key] = value
            store.update(typed)
        }
        func settings(_ blockID: String) -> [String: String]? {
            store.tenant(id: lab.id)?.blockSelections.first { $0.blockID == blockID }?.settings
        }

        // select a block, type settings, Undo, Redo
        var selected = lab
        selected.blockSelections = [BlockSelection(blockID: "checkin-inventory")]
        step(selected, "Select Check-in & Inventory")
        try type("check_in_frequency", "30", in: "checkin-inventory")
        undoManager.undo()
        #expect(settings("checkin-inventory") == nil)
        undoManager.redo()
        #expect(settings("checkin-inventory")?["check_in_frequency"] == "30")
        // and again, with one more setting typed in between
        try type("run_login_policies", "false", in: "checkin-inventory")
        undoManager.undo()
        undoManager.redo()
        #expect(settings("checkin-inventory") == ["check_in_frequency": "30", "run_login_policies": "false"])

        // a preset that adds two blocks
        var preset = try #require(store.tenant(id: lab.id))
        preset.blockSelections += [BlockSelection(blockID: "categories"), BlockSelection(blockID: "device-groups")]
        step(preset, "Apply Preset")
        try type("prefix", "IT", in: "device-groups")
        undoManager.undo()
        #expect(store.tenant(id: lab.id)?.blockSelections.map(\.blockID) == ["checkin-inventory"])
        undoManager.redo()
        #expect(store.tenant(id: lab.id)?.blockSelections.map(\.blockID) == ["checkin-inventory", "categories", "device-groups"])
        #expect(settings("device-groups")?["prefix"] == "IT")
        #expect(settings("checkin-inventory")?["check_in_frequency"] == "30")

        // a removal: Undo brings the block back, settings are typed, Redo
        // removes it again, and the next Undo brings it back as it was then
        var removed = try #require(store.tenant(id: lab.id))
        removed.blockSelections.removeAll { $0.blockID == "categories" }
        step(removed, "Remove Categories")
        undoManager.undo()
        try type("name_suffix", "EU", in: "categories")
        undoManager.redo()
        #expect(settings("categories") == nil)
        undoManager.undo()
        #expect(settings("categories")?["name_suffix"] == "EU")
        #expect(store.tenant(id: lab.id)?.blockSelections.map(\.blockID) == ["checkin-inventory", "categories", "device-groups"])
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
        #expect(Day0Service.tokenState([.init(name: "Main", expiration: "2027-06-04"), .init(name: "Branch", expiration: nil)],
                                       renewal: renewal, now: now)
                == .done(detail: "“Main” connected, token expires 2027-06-04; “Branch” connected."))
        // the second one expired: not hidden behind the first
        #expect(Day0Service.tokenState([.init(name: "Main", expiration: "2027-06-04"), .init(name: "Branch", expiration: "2026-11-30")],
                                       renewal: renewal, now: now)
                == .pending(detail: "The token of “Branch” expired on 2026-11-30. \(renewal)"))
        // Apps and Books dates carry a time; a token is good through its own day
        #expect(Day0Service.tokenState([.init(name: "Store", expiration: "2026-12-24T00:00:00.000+0000")],
                                       renewal: Day0Service.vppRenewal, now: now)
                == .done(detail: "“Store” connected, token expires 2026-12-24."))
        #expect(Day0Service.tokenState([.init(name: "A", expiration: "2026-01-01"), .init(name: "B", expiration: "2026-02-01")],
                                       renewal: renewal, now: now)
                == .pending(detail: "Tokens expired: “A” on 2026-01-01, “B” on 2026-02-01. \(renewal)"))
    }

    @Test("An expired token is renewed in Jamf Pro on its own instance or location, never uploaded as a new one")
    func day0ExpiredTokenIsRenewedInJamfPro() {
        let now = ISO8601DateFormatter().date(from: "2026-12-24T09:00:00Z")!
        let tokens: [Day0Service.Token] = [
            .init(id: "1", name: "Main", expiration: "2027-06-04"),
            .init(id: "7", name: "Branch", expiration: "2026-11-30"),
        ]
        #expect(Day0Service.expired(tokens, now: now).map(\.id) == ["7"])

        let jamfPro = URL(string: "https://example.jamfcloud.com")!
        // the same page with and without a slash after the server address
        for server in ["https://example.jamfcloud.com", "https://example.jamfcloud.com/"] {
            let base = URL(string: server)!
            #expect(Day0Service.adePage(jamfProURL: base, id: "7")?.absoluteString
                    == "https://example.jamfcloud.com/deviceEnrollmentProgramInstances.html?id=7&o=r")
            #expect(Day0Service.vppPage(jamfProURL: base, id: "3")?.absoluteString
                    == "https://example.jamfcloud.com/view/settings/global-management/volume-purchasing/locations/3")
        }
        // no link without the address or an ID of digits only
        #expect(Day0Service.adePage(jamfProURL: nil, id: "7") == nil)
        #expect(Day0Service.vppPage(jamfProURL: nil, id: "3") == nil)
        #expect(Day0Service.adePage(jamfProURL: jamfPro, id: nil) == nil)
        #expect(Day0Service.adePage(jamfProURL: jamfPro, id: "") == nil)
        for id in ["3&o=e", "3/../../dashboard", "3?x=1", "٣", " 3"] {
            #expect(Day0Service.adePage(jamfProURL: jamfPro, id: id) == nil)
            #expect(Day0Service.vppPage(jamfProURL: jamfPro, id: id) == nil)
        }

        // the step with an expired token offers the page, not the upload
        let expired = Day0Step(id: "ade", title: "Automated Device Enrollment",
                               state: .pending(detail: ""),
                               renewals: [.init(name: "Branch", page: Day0Service.adePage(jamfProURL: jamfPro, id: "7"))])
        #expect(!expired.offersTokenUpload)
        // a tenant without any instance keeps the upload
        #expect(Day0Step(id: "ade", title: "Automated Device Enrollment", state: .pending(detail: "")).offersTokenUpload)

        // the texts send the admin to the existing instance or location, never to an upload here
        for renewal in [Day0Service.adeRenewal, Day0Service.vppRenewal] {
            #expect(renewal.contains("existing"))
            #expect(renewal.contains("in Jamf Pro"))
            #expect(!renewal.contains("upload it here"))
        }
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
