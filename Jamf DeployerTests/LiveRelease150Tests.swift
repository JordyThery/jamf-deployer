import Foundation
import Testing
import JamfDeployerCore
import JTKit
import JTKitLiveCheck
@testable import Jamf_Deployer

// The 1.5.0 live checks, on jamf-test-b (Jamf Platform API) only. Not part
// of every release check: run one at a time with
//   JD_LIVE_150=1 Scripts/release-check.sh --only <test>
// so each runs as a live step, with the run's gateway, ledger and cleanup.
// Every object is named with the run's prefix; the engine's own writes are
// checked first with `LiveDeployTests.requireOnlyTestObjects`, and objects
// the engine made are added to the ledger, as in LiveCheckTests.swift.

private let live = LiveCheckRun.isEnabled

/// A tenant record, store and deploy service in a temporary folder, as the
/// other live checks use them; secrets stay in memory.
@MainActor
private struct LiveWorkspace {
    let root: URL
    let tools: ToolDoorway
    let tenantStore: TenantStore
    let catalogSources: CatalogSourceStore
    let service: TenantDeployService

    init() {
        DemoSecretVault.keepEverythingInMemory()
        root = FileManager.default.temporaryDirectory.appending(path: "jd-live-\(UUID().uuidString)", directoryHint: .isDirectory)
        let storeURL = root.appending(path: "store")
        tools = ToolDoorway.real(isDemoOn: { false })
        tenantStore = TenantStore(rootURL: storeURL.appending(path: "tenants"))
        catalogSources = CatalogSourceStore(fileURL: storeURL.appending(path: "catalog-sources.json"), tools: tools)
        service = TenantDeployService(tenantStore: tenantStore, activityLog: ActivityLog(), catalogSources: catalogSources,
                                      storeURL: storeURL, tools: tools)
    }

    func addTenant(_ target: LiveTenant, name: String, prefix: String) throws -> Tenant {
        var tenant = try target.tenant(name: name)
        tenant.namePrefix = prefix
        tenantStore.add(tenant)
        #expect(TenantSecrets(tenantID: tenant.id).platformClientSecret.save(target.secret))
        return tenant
    }

    func current(_ tenant: Tenant) throws -> Tenant {
        try #require(tenantStore.tenant(id: tenant.id))
    }

    func writeOverride(_ hcl: String, for tenant: Tenant) throws -> URL {
        let override = service.adoptedURL(for: tenant).appending(path: "override-jtktest.tf")
        try FileManager.default.createDirectory(at: override.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(hcl.utf8).write(to: override)
        return override
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// Platform API lists (Blueprints, device groups), every page.
private struct PlatformObject: Decodable { let id: String; let name: String }

extension LiveTenant {
    func platformList(_ path: String) async throws -> [(id: String, name: String)] {
        struct Page: Decodable { let results: [PlatformObject] }
        var all: [(id: String, name: String)] = []
        for page in 0..<50 {
            let response = try await api.send(HTTPRequest(path: path, query: [
                URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "page-size", value: "100"),
            ], accept: "application/json"))
            let results = try JSONDecoder().decode(Page.self, from: response.data).results
            all += results.map { (id: $0.id, name: $0.name) }
            if results.count < 100 { break }
        }
        return all
    }
}

@MainActor
@Suite("Live: 1.5.0 on jamf-test-b", .enabled(if: live), .serialized)
struct LiveRelease150Tests {
    static let role = "jamf-test-b"
    static let blueprintsPath = "blueprints/v1/blueprints"
    static let deviceGroupsPath = "device-groups/v1/device-groups"

    /// The repository this source was built from (live checks run debug builds).
    static var repoRoot: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private func target(_ run: LiveCheckRun) throws -> LiveTenant {
        let target = try #require(try LiveTenant.all(run).first { $0.role == Self.role }, "\(Self.role) isn't part of this run")
        try run.requireEngineTarget(role: Self.role, service: target.service, host: target.entry.host,
                                    region: target.entry.region, environmentID: target.entry.environmentID)
        return target
    }

    private func step(_ name: String) -> String { "\(Self.role): \(name)" }

    // MARK: 1. State written by 1.4.0's engine, opened by 1.5.0

    /// A category and a script deployed by 1.4.0's engine (OpenTofu 1.13.12,
    /// jamfplatform 1.11.0, fetched by 1.4.0's own pinned `Vendor/fetch.sh`
    /// into `build/engine-1.4.0`), in the workspace 1.5.0 generated and
    /// previewed (the preview is the check that only test objects are
    /// touched); then 1.5.0 checks for changes and previews: no changes;
    /// then 1.5.0 removes both.
    @Test func stateFrom140OpensIn150() async throws {
        let run = try LiveCheckRun.current()
        let target = try target(run)
        let workspace = LiveWorkspace()
        defer { workspace.remove() }
        let service = workspace.service

        let oldVendor = Self.repoRoot.appending(path: "build/engine-1.4.0/Vendor")
        let oldTofu = oldVendor.appending(path: "opentofu/bin/tofu")
        let oldMirror = oldVendor.appending(path: "providers/registry.opentofu.org/jamf/jamfplatform/terraform-provider-jamfplatform_1.11.0_darwin_arm64.zip")
        try #require(FileManager.default.isExecutableFile(atPath: oldTofu.path), "Run 1.4.0's Vendor/fetch.sh into build/engine-1.4.0 first")
        try #require(FileManager.default.fileExists(atPath: oldMirror.path))

        let tenant = try workspace.addTenant(target, name: "\(run.prefix) Tenant 1.4.0", prefix: "\(run.prefix) – ")
        let categoryName = "\(run.prefix) – 1.4.0 Category"
        let scriptName = "\(run.prefix) – 1.4.0 Script"
        let override = try workspace.writeOverride(
            LiveDeployTests.configuration(for: target.service, category: categoryName, script: scriptName), for: tenant)

        // 1.5.0 generates the workspace; its preview checks what will be touched.
        let planned = try await service.preview(tenant: workspace.current(tenant))
        try LiveDeployTests.requireOnlyTestObjects(planned, run: run)
        #expect(planned.summary.counts[.create] == 2)
        // Like the preview sheet closing without deploying: 1.4.0's engine deploys.
        service.abandonPreview(tenant: tenant)

        // The same workspace for 1.4.0's engine: its plugin version, its mirror.
        let generated = workspace.tenantStore.workspaceURL(for: tenant).appending(path: "generated")
        for file in try FileManager.default.contentsOfDirectory(at: generated, includingPropertiesForKeys: nil)
        where file.pathExtension == "tf" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("jamf/jamfplatform") else { continue }
            try Data(text.replacingOccurrences(of: "\"\(EngineInfo.jamfPlatformProviderVersion)\"", with: "\"1.11.0\"").utf8)
                .write(to: file)
        }
        try? FileManager.default.removeItem(at: generated.appending(path: ".terraform"))
        try? FileManager.default.removeItem(at: generated.appending(path: ".terraform.lock.hcl"))
        let cliConfig = workspace.root.appending(path: "tofu-1.4.0.tfrc")
        try Data("""
        provider_installation {
          filesystem_mirror {
            path    = "\(oldVendor.appending(path: "providers").path)"
            include = ["registry.opentofu.org/*/*"]
          }
          direct {
            exclude = ["registry.opentofu.org/*/*"]
          }
        }
        """.utf8).write(to: cliConfig)
        let environment: [String: String] = [
            "JAMFPLATFORM_BASE_URL": tenant.region.gatewayURL.absoluteString,
            "JAMFPLATFORM_CLIENT_ID": target.signInID,
            "JAMFPLATFORM_CLIENT_SECRET": target.secret,
            "JAMFPLATFORM_ENVIRONMENT_ID": try #require(target.entry.environmentID).lowercased(),
            "TF_ENCRYPTION": TenantDeployService.encryptionConfiguration(passphrase: try service.statePassphrase(for: tenant)),
        ]
        let old = EngineRunner(configuration: EngineRunner.Configuration(
            engineURL: oldTofu, workingDirectory: generated, cliConfigURL: cliConfig,
            environment: environment, tools: workspace.tools))
        let initialized = try await old.run(arguments: ["init", "-input=false"])
        try #require(initialized.exitCode == 0, "1.4.0's engine didn't initialize: \(initialized.rawLines.suffix(8))")
        let oldPlan = try await old.run(arguments: ["plan", "-input=false", "-parallelism=1", "-out=jtktest-1.4.0.tfplan"])
        try #require(oldPlan.exitCode == 0, "1.4.0's plan failed: \(oldPlan.rawLines.suffix(8))")
        // Before the apply: everything 1.4.0's plan would change is a test object.
        let planJSON = try await old.checkedOutput(arguments: ["show", "-json", "jtktest-1.4.0.tfplan"])
        let changes = ((try JSONSerialization.jsonObject(with: planJSON) as? [String: Any])?["resource_changes"] as? [[String: Any]]) ?? []
        let touched = changes.filter { (($0["change"] as? [String: Any])?["actions"] as? [String]) != ["no-op"] }
        for change in touched {
            let name = ((change["change"] as? [String: Any])?["after"] as? [String: Any])?["name"] as? String ?? ""
            guard name.hasPrefix(run.prefix) else {
                throw LiveCheckRun.RunError.notAllowed("1.4.0's plan touches \(change["address"] ?? "?"), not a test object")
            }
        }
        #expect(touched.count == 2)
        let applied = try await old.run(arguments: ["apply", "-input=false", "-parallelism=1", "jtktest-1.4.0.tfplan"])
        let category = try await target.list("categories").first { $0.name == categoryName }
        let script = try await target.list("scripts").first { $0.name == scriptName }
        if let category { try run.recordCreated(role: Self.role, service: target.service, resource: "categories", id: category.id, name: categoryName) }
        if let script { try run.recordCreated(role: Self.role, service: target.service, resource: "scripts", id: script.id, name: scriptName) }
        let stateJSON = try await old.checkedOutput(arguments: ["show", "-json"])
        let writer = (try JSONSerialization.jsonObject(with: stateJSON) as? [String: Any])?["terraform_version"] as? String ?? "?"
        let deployedOld = applied.exitCode == 0 && category != nil && script != nil
        run.record(step: step("1.4.0's engine deploys a category and a script"), passed: deployedOld,
                   note: "state written by OpenTofu \(writer) with jamfplatform 1.11.0")
        try #require(deployedOld, "\(applied.rawLines.suffix(8))")

        // 1.5.0 reads that state: Check for Changes clean, Preview no changes.
        try await service.checkDrift(tenant: workspace.current(tenant))
        let report = try #require(try workspace.current(tenant).driftReport)
        #expect(report.actionableObjects.isEmpty, "\(report.actionableObjects.map(\.address))")
        run.record(step: step("1.5.0 (jamfplatform \(EngineInfo.jamfPlatformProviderVersion)): Check for Changes on 1.4.0's state is clean"),
                   passed: report.actionableObjects.isEmpty,
                   note: report.actionableObjects.isEmpty ? nil : report.actionableObjects.map(\.address).joined(separator: ", "))
        let again = try await service.preview(tenant: workspace.current(tenant))
        try LiveDeployTests.requireOnlyTestObjects(again, run: run)
        let changed = again.summary.groups.flatMap(\.changes).filter { $0.kind != .unchanged }
        #expect(changed.isEmpty, "\(changed.map(\.address))")
        run.record(step: step("1.5.0: Preview of 1.4.0's state shows no changes"), passed: changed.isEmpty,
                   note: changed.isEmpty ? nil : changed.map { "\($0.kind) \($0.address)" }.joined(separator: ", "))
        service.abandonPreview(tenant: tenant)

        // 1.5.0 removes both.
        try FileManager.default.removeItem(at: override)
        let removal = try await service.preview(tenant: workspace.current(tenant))
        try LiveDeployTests.requireOnlyTestObjects(removal, run: run)
        #expect(removal.summary.counts[.remove] == 2)
        let removed = try await service.deploy(tenant: workspace.current(tenant), session: removal)
        let categoriesLeft = try await target.list("categories").contains { $0.name == categoryName }
        let scriptsLeft = try await target.list("scripts").contains { $0.name == scriptName }
        let gone = !categoriesLeft && !scriptsLeft
        #expect(removed.errors.isEmpty && gone)
        run.record(step: step("1.5.0 removes both"), passed: removed.errors.isEmpty && gone)
        try await service.removeTenant(workspace.current(tenant))
        #expect(run.network.refusals.isEmpty, "\(run.network.refusals)")
    }

    // MARK: 3. A settings-only export with jamformer 0.8.0

    /// Only settings-style types: jamformer has nothing to search, the app
    /// reads "No resources to query" from the diagnostics file it named and
    /// retries with the helper type, whose files it drops. Reads only.
    @Test func settingsOnlyExport() async throws {
        let run = try LiveCheckRun.current()
        let target = try target(run)
        let terraform = try #require(TerraformManager().binaryURL, "Terraform \(TerraformManager.pinnedVersion) isn't downloaded")
        let tenant = try target.tenant(name: "\(run.prefix) Export")
        let runner = JamformerRunner(tools: ToolDoorway.real(isDemoOn: { false }))
        let lines = LineLog()
        let types = ["computer_check_in_settings", "computer_inventory_collection_settings"]
        let result = try await runner.export(tenant: tenant, clientSecret: target.secret, includeResources: types,
                                             includePackageFiles: false, terraformPath: terraform.path,
                                             onLine: { lines.append($0) })
        defer { try? FileManager.default.removeItem(at: result.outputURL) }
        let retried = lines.all.contains { $0.contains("retrying with a helper type") }
        let objects = try ExportedObjectInventory.scan(directory: result.outputURL)
        let exportedTypes = Set(objects.map(\.resourceType))
        let diagnosticsGone = !FileManager.default.fileExists(atPath: JamformerRunner.diagnosticsURL(for: result.outputURL).path)
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: JamformerRunner.toolTemporaryFolder.path)) ?? [])
            .filter { $0.hasPrefix("jamformer-query-events") }
        let passed = result.exitCode == 0 && retried
            && exportedTypes == ["jamfplatform_pro_computer_check_in_settings", "jamfplatform_pro_computer_inventory_collection_settings"]
            && diagnosticsGone && leftovers.isEmpty
        #expect(result.exitCode == 0, "\(result.logLines.suffix(10))")
        #expect(retried, "The retry wasn't started")
        #expect(exportedTypes == ["jamfplatform_pro_computer_check_in_settings", "jamfplatform_pro_computer_inventory_collection_settings"],
                "\(exportedTypes.sorted())")
        #expect(diagnosticsGone && leftovers.isEmpty)
        run.record(step: step("settings-only export: \"No resources to query\" read from the diagnostics file, retried with the helper type"),
                   passed: passed,
                   note: "exit \(result.exitCode); \(objects.count) objects of \(exportedTypes.count) types; diagnostics file removed: \(diagnosticsGone); query-event files left: \(leftovers.count)")
        #expect(run.network.refusals.isEmpty, "\(run.network.refusals)")
    }

    // MARK: 4a. Check-in & Inventory

    /// The demo catalog's Check-in & Inventory block (1.0.1, from the
    /// catalog checkout next to this repository): the tenant's settings are
    /// read and saved, the block is previewed (jamfplatform 1.13.0 reads the
    /// network state change triggers from policy properties), and the
    /// settings are read back. The guard before any engine write refuses a
    /// plan that touches tenant-wide settings (they carry no test prefix),
    /// so nothing is deployed and nothing needs putting back.
    @Test func checkInAndInventory() async throws {
        let run = try LiveCheckRun.current()
        let target = try target(run)
        let workspace = LiveWorkspace()
        defer { workspace.remove() }

        func settings() async throws -> [String: Data] {
            var saved: [String: Data] = [:]
            for path in ["pro/v3/check-in", "pro/v2/computer-inventory-collection-settings"] {
                let response = try await target.api.send(HTTPRequest(path: path, accept: "application/json"))
                let object = try JSONSerialization.jsonObject(with: response.data)
                saved[path] = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
            return saved
        }
        let before = try await settings()
        run.record(step: step("check-in and inventory settings read and saved"), passed: before.count == 2)

        let catalog = Self.repoRoot.deletingLastPathComponent().appending(path: "jamf-deployer-catalog", directoryHint: .isDirectory)
        let block = try String(contentsOf: catalog.appending(path: "blocks/checkin-inventory/block.json"), encoding: .utf8)
        #expect(block.contains("\"policies:read\"") && block.contains("\"policies:update\""))
        let source = try workspace.catalogSources.addSource(name: "JTKTEST demo catalog", folderURL: catalog)
        var tenant = try workspace.addTenant(target, name: "\(run.prefix) Check-in", prefix: "\(run.prefix) – ")
        tenant.blockSelections = [BlockSelection(blockID: "checkin-inventory", sourceID: source.id.uuidString)]
        workspace.tenantStore.update(tenant)

        let preview: PreviewSession
        do {
            preview = try await workspace.service.preview(tenant: workspace.current(tenant))
        } catch {
            run.record(step: step("Check-in & Inventory 1.0.1 previews on jamfplatform \(EngineInfo.jamfPlatformProviderVersion)"),
                       passed: false, note: String(describing: error))
            throw error
        }
        let changes = preview.summary.groups.flatMap(\.changes).filter { $0.kind != .unchanged }
        run.record(step: step("Check-in & Inventory 1.0.1 previews on jamfplatform \(EngineInfo.jamfPlatformProviderVersion)"),
                   passed: true, note: changes.map { "\($0.kind) \($0.resourceType)" }.joined(separator: ", "))
        var refused = false
        do { try LiveDeployTests.requireOnlyTestObjects(preview, run: run) } catch { refused = true }
        #expect(refused, "The guard let a plan with tenant-wide settings through")
        run.record(step: step("deploy skipped: the live-check guard refuses tenant-wide settings"), passed: refused)
        workspace.service.abandonPreview(tenant: tenant)

        let after = try await settings()
        #expect(after == before, "The settings changed")
        run.record(step: step("check-in and inventory settings read back unchanged"), passed: after == before)
        try await workspace.service.removeTenant(workspace.current(tenant))
        #expect(run.network.refusals.isEmpty, "\(run.network.refusals)")
    }

    // MARK: 4b and the Wi-Fi check: Blueprints

    /// An empty static device group and a Blueprint with a made-up Wi-Fi
    /// network (deployed by the engine, not deployed to devices), and a
    /// Blueprint without steps made through the gateway. Captured: the empty
    /// Blueprint is left out with its note; the Wi-Fi Blueprint's hidden
    /// password becomes a secret setting. The captured block, under another
    /// test name, stops in Preview until a password is entered (and again
    /// for the asterisks), then deploys and checks clean. Everything is
    /// removed afterwards.
    @Test func blueprintsCaptureAndHiddenPassword() async throws {
        let run = try LiveCheckRun.current()
        let target = try target(run)
        let terraform = try #require(TerraformManager().binaryURL, "Terraform \(TerraformManager.pinnedVersion) isn't downloaded")
        let workspace = LiveWorkspace()
        defer { workspace.remove() }
        let service = workspace.service

        // 1. The originals.
        let prefix = "\(run.prefix) – "
        let groupName = "\(prefix)Empty Group"
        let wifiName = "\(prefix)Wi-Fi Blueprint"
        let emptyName = "\(prefix)Empty Blueprint"
        let source = try workspace.addTenant(target, name: "\(run.prefix) Blueprints", prefix: prefix)
        let override = try workspace.writeOverride("""
        resource "jamfplatform_device_group" "jtktest" {
          name        = "\(groupName)"
          description = "JTKTEST: empty static group"
          group_type  = "static"
          device_type = "computer"
        }

        resource "jamfplatform_blueprints_blueprint" "jtktest" {
          name          = "\(wifiName)"
          description   = "JTKTEST: made-up Wi-Fi network"
          deployed      = false
          device_groups = [jamfplatform_device_group.jtktest.id]

          component_blocks = [
            {
              name = "Wi-Fi"
              legacy_payloads = [
                {
                  payload_type = "com.apple.wifi.managed"
                  settings = jsonencode({
                    SSID_STR       = "JTKTEST-Made-Up-Network"
                    HIDDEN_NETWORK = false
                    AutoJoin       = true
                    EncryptionType = "WPA2"
                    Password       = "JTKTEST-original-1"
                    SetupModes     = ["System"]
                  })
                }
              ]
            }
          ]
        }

        """, for: source)
        let first = try await service.preview(tenant: workspace.current(source))
        try LiveDeployTests.requireOnlyTestObjects(first, run: run)
        #expect(first.summary.counts[.create] == 2)
        let deployed = try await service.deploy(tenant: workspace.current(source), session: first)
        let groups = try await target.platformList(Self.deviceGroupsPath)
        let blueprints = try await target.platformList(Self.blueprintsPath)
        let group = groups.first { $0.name == groupName }
        let wifi = blueprints.first { $0.name == wifiName }
        if let group { try run.recordCreated(role: Self.role, service: target.service, resource: "device-groups", id: group.id, name: groupName) }
        if let wifi { try run.recordCreated(role: Self.role, service: target.service, resource: "blueprints", id: wifi.id, name: wifiName) }
        run.record(step: step("a Wi-Fi Blueprint with a made-up password, scoped to an empty static group"),
                   passed: deployed.errors.isEmpty && group != nil && wifi != nil,
                   note: deployed.errors.isEmpty ? nil : deployed.errors.joined(separator: "; "))
        try #require(deployed.errors.isEmpty && group != nil && wifi != nil, "\(deployed.errors)")
        let groupID = try #require(group?.id)

        // A Blueprint without steps, as Jamf allows one to be saved (through the gateway).
        var emptyID: String?
        do {
            let body = try JSONSerialization.data(withJSONObject: [
                "name": emptyName, "description": "JTKTEST: no steps",
                "scope": ["deviceGroups": [groupID]], "steps": [],
            ] as [String: Any])
            let created = try await target.api.send(HTTPRequest(method: "POST", path: Self.blueprintsPath, body: body,
                                                                 accept: "application/json", contentType: "application/json"))
            emptyID = (try JSONSerialization.jsonObject(with: created.data) as? [String: Any])?["id"] as? String
            run.record(step: step("a Blueprint without steps, made through the API"), passed: emptyID != nil)
        } catch {
            run.record(step: step("a Blueprint without steps, made through the API"), passed: false,
                       note: "Jamf refused it: \(String(describing: error).prefix(300))")
        }

        // 2. Export both kinds and capture.
        let runner = JamformerRunner(tools: workspace.tools)
        let export = try await runner.export(tenant: workspace.current(source), clientSecret: target.secret,
                                             includeResources: ["blueprints", "device_groups"], includePackageFiles: false,
                                             terraformPath: terraform.path)
        defer { try? FileManager.default.removeItem(at: export.outputURL) }
        try #require(export.exitCode == 0, "\(export.logLines.suffix(10))")
        let exported = try ExportedObjectInventory.scan(directory: export.outputURL)
        func address(_ name: String) -> String? { exported.first { $0.displayName == name }?.address }

        // What the export holds for the Wi-Fi password, as yes/no answers and
        // the shape of the line (values replaced), never the value itself.
        var shape: [String] = []
        let files = (FileManager.default.enumerator(at: export.outputURL, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        do {
            for file in files where file.pathExtension == "tf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8), text.contains(wifiName) else { continue }
                shape.append("original value present: \(text.contains("JTKTEST-original-1"))")
                shape.append("asterisks present: \(text.contains("****"))")
                for line in text.split(separator: "\n") where line.localizedCaseInsensitiveContains("password") {
                    shape.append(line.replacing(/"(?:[^"\\]|\\.)*"/) { _ in "\"…\"" }
                        .trimmingCharacters(in: .whitespaces).prefix(160).description)
                }
            }
        }
        shape.append("secret findings in the export: \(export.secretFindings.count)")
        run.record(step: step("what the export holds for the Wi-Fi password"), passed: true, note: shape.joined(separator: "; "))
        let catalogRoot = workspace.root.appending(path: "captured", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: catalogRoot, withIntermediateDirectories: true)
        try Data(#"{"id":"jtktest-captured","name":"JTKTEST captured","schemaVersion":1}"#.utf8)
            .write(to: catalogRoot.appending(path: "catalog.json"))
        func capture(_ blockID: String, keeping names: [String]) throws -> BlockCapture.Result {
            let staging = workspace.root.appending(path: "staging-\(blockID)", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: export.outputURL, to: staging)
            defer { try? FileManager.default.removeItem(at: staging) }
            try ExportedObjectInventory.prune(directory: staging, keeping: Set(names.compactMap(address)))
            return try BlockCapture.capture(BlockCapture.Request(
                blockID: blockID, name: "JTKTEST \(blockID)", summary: "Captured by the live check.",
                namePrefix: prefix, sourceDirectory: staging, catalogRootDirectory: catalogRoot,
                secretFindings: export.secretFindings, originTenantScopeID: source.scopeID,
                rebind: .fidelity, prefixAllNames: false, resolutionDirectory: export.outputURL))
        }

        if emptyID != nil {
            let emptyNote = "Left out the Blueprint “\(emptyName)”: it has no steps"
            let emptyExported = address(emptyName) != nil
            let captured = try? capture("jtktest-empty-blueprint", keeping: [emptyName, groupName])
            let noted = captured?.warnings.contains { $0.hasPrefix(emptyNote) } ?? false
            let blockText = (try? String(contentsOf: catalogRoot.appending(path: "blocks/jtktest-empty-blueprint/main.tf"), encoding: .utf8)) ?? ""
            let leftOut = !blockText.contains(emptyName.replacingOccurrences(of: prefix, with: ""))
            #expect(emptyExported && noted && leftOut)
            run.record(step: step("capture leaves the Blueprint without steps out, with its note"), passed: emptyExported && noted && leftOut,
                       note: "exported: \(emptyExported); note: \(noted); left out of the block: \(leftOut)")
        }

        let captured = try capture("jtktest-wifi", keeping: [wifiName, groupName])
        do {
            let folder = catalogRoot.appending(path: "blocks/jtktest-wifi", directoryHint: .isDirectory)
            var lines = ["kept addresses: \([wifiName, groupName].map { address($0) ?? "none" })"]
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.sorted() ?? [] where name.hasSuffix(".tf") {
                let text = (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? ""
                let headers = text.matches(of: /resource\s+"[a-z0-9_]+"\s+"[A-Za-z0-9_-]+"/).map { String($0.output) }
                lines.append("\(name): \(headers); asterisks: \(text.contains("****")); Password lines: \(text.split(separator: "\n").filter { $0.contains("Password") }.map { $0.replacing(/"(?:[^"\\]|\\.)*"/) { _ in "\"…\"" }.trimmingCharacters(in: .whitespaces) })")
            }
            run.record(step: step("what the captured Wi-Fi block holds"), passed: true, note: lines.joined(separator: "; "))
        }
        let secret = captured.secretSettings.first { $0.rule == "Hidden by Jamf" }
        #expect(secret != nil, "\(captured.secretSettings) \(captured.warnings)")
        run.record(step: step("capture turns the hidden Wi-Fi password into a secret setting"), passed: secret != nil,
                   note: secret.map { "“\($0.title)”" } ?? captured.warnings.joined(separator: " "))

        // 3. The captured block under another test name.
        let catalogSource = try workspace.catalogSources.addSource(name: "JTKTEST captured", folderURL: catalogRoot)
        var copy = try workspace.addTenant(target, name: "\(run.prefix) Blueprint Copy", prefix: "\(prefix)Copy – ")
        copy.blockSelections = [BlockSelection(blockID: "jtktest-wifi", sourceID: catalogSource.id.uuidString)]
        workspace.tenantStore.update(copy)
        let copyGroupName = "\(prefix)Copy – Empty Group"
        let copyWifiName = "\(prefix)Copy – Wi-Fi Blueprint"

        if let secret {
            do {
                _ = try await service.preview(tenant: workspace.current(copy))
                Issue.record("Preview didn't stop without the password")
                service.abandonPreview(tenant: copy)
                run.record(step: step("Preview stops and asks for the password"), passed: false)
            } catch let error as TenantDeployService.DeployError {
                let asks: Bool
                if case .missingSecretSetting = error { asks = true } else { asks = false }
                run.record(step: step("Preview stops and asks for the password"), passed: asks,
                           note: PreviewDeploySheet.failureMessage(error, for: .platform))
            }
            let item = TenantSecrets(tenantID: copy.id).blockSetting(blockID: "jtktest-wifi", key: secret.key)
            #expect(item.save("**********"))
            do {
                _ = try await service.preview(tenant: workspace.current(copy))
                run.record(step: step("Preview refuses the asterisks as the password"), passed: false)
            } catch let error as TenantDeployService.DeployError {
                let refused: Bool
                if case .maskedSecretSetting = error { refused = true } else { refused = false }
                run.record(step: step("Preview refuses the asterisks as the password"), passed: refused,
                           note: PreviewDeploySheet.failureMessage(error, for: .platform))
            }
            #expect(item.save("JTKTEST-made-up-2"))
        }

        let copyPreview = try await service.preview(tenant: workspace.current(copy))
        try LiveDeployTests.requireOnlyTestObjects(copyPreview, run: run)
        let creates = copyPreview.summary.counts[.create] ?? 0
        let copyDeploy = try await service.deploy(tenant: workspace.current(copy), session: copyPreview)
        let copyGroup = try await target.platformList(Self.deviceGroupsPath).first { $0.name == copyGroupName }
        let copyWifi = try await target.platformList(Self.blueprintsPath).first { $0.name == copyWifiName }
        if let copyGroup { try run.recordCreated(role: Self.role, service: target.service, resource: "device-groups", id: copyGroup.id, name: copyGroupName) }
        if let copyWifi { try run.recordCreated(role: Self.role, service: target.service, resource: "blueprints", id: copyWifi.id, name: copyWifiName) }
        let copied = copyDeploy.errors.isEmpty && copyWifi != nil
        run.record(step: step("with a made-up password, the captured Blueprint deploys under another test name"), passed: copied,
                   note: "\(creates) create" + (copyDeploy.errors.isEmpty ? "" : "; " + copyDeploy.errors.joined(separator: "; ")))

        if copied {
            try await service.checkDrift(tenant: workspace.current(copy))
            let report = try #require(try workspace.current(copy).driftReport)
            #expect(report.actionableObjects.isEmpty, "\(report.actionableObjects.map(\.address))")
            run.record(step: step("Check for Changes on the deployed copy is clean"), passed: report.actionableObjects.isEmpty,
                       note: report.actionableObjects.isEmpty ? nil : report.actionableObjects.map(\.address).joined(separator: ", "))
        }

        // 4. Remove everything: the copy, the empty Blueprint, the originals.
        var copyNow = try workspace.current(copy)
        copyNow.blockSelections = []
        workspace.tenantStore.update(copyNow)
        let copyRemoval = try await service.preview(tenant: workspace.current(copy))
        try LiveDeployTests.requireOnlyTestObjects(copyRemoval, run: run)
        let copyRemoved = try await service.deploy(tenant: workspace.current(copy), session: copyRemoval)
        #expect(copyRemoved.errors.isEmpty, "\(copyRemoved.errors)")
        try await service.removeTenant(workspace.current(copy))
        if let emptyID {
            _ = try await target.api.send(HTTPRequest(method: "DELETE", path: "\(Self.blueprintsPath)/\(emptyID)"))
        }
        try FileManager.default.removeItem(at: override)
        let removal = try await service.preview(tenant: workspace.current(source))
        try LiveDeployTests.requireOnlyTestObjects(removal, run: run)
        let removed = try await service.deploy(tenant: workspace.current(source), session: removal)
        try await service.removeTenant(workspace.current(source))
        let leftGroups = try await target.platformList(Self.deviceGroupsPath).filter { $0.name.hasPrefix(run.prefix) }
        let leftBlueprints = try await target.platformList(Self.blueprintsPath).filter { $0.name.hasPrefix(run.prefix) }
        let clean = copyRemoved.errors.isEmpty && removed.errors.isEmpty && leftGroups.isEmpty && leftBlueprints.isEmpty
        #expect(clean, "left: \(leftGroups.map(\.name)) \(leftBlueprints.map(\.name))")
        run.record(step: step("the Blueprints and groups are removed"), passed: clean,
                   note: clean ? nil : "\(leftGroups.count) groups, \(leftBlueprints.count) Blueprints left")
        #expect(run.network.refusals.isEmpty, "\(run.network.refusals)")
    }
}

/// Collects jamformer's lines from its callback.
private final class LineLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
