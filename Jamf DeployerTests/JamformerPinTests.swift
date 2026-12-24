import CryptoKit
import Foundation
import os
import Testing
import JamfDeployerCore
import JTKit
@testable import Jamf_Deployer

// Capture, Adopt and Clone run jamformer. Left to itself it downloads the
// newest engine plugin, whose attribute names the bundled engine may not
// know yet; every launch must name the bundled plugin version.

/// Every jamformer launch the doorway was asked for.
private final class Launches: Sendable {
    private let launches = OSAllocatedUnfairLock<[ToolDoorway.Launch]>(initialState: [])
    var all: [ToolDoorway.Launch] { launches.withLock { $0 } }
    func record(_ launch: ToolDoorway.Launch) { launches.withLock { $0.append(launch) } }
}

@Suite("jamformer uses the bundled plugin versions")
struct JamformerPinTests {
    static let providers: [(name: String, version: String)] = [
        ("jamfplatform", EngineInfo.jamfPlatformProviderVersion),
        ("jamfpro", EngineInfo.jamfProProviderVersion),
        ("jamfprotect", EngineInfo.jamfProtectProviderVersion),
    ]

    /// Fails unless the launch pins `version`, as an argument and in the environment.
    private func expectPinned(_ launch: ToolDoorway.Launch, to version: String) {
        #expect(launch.tool == .jamformer)
        let index = launch.arguments.firstIndex(of: "-provider-version")
        #expect(index != nil, "launched without -provider-version: \(launch.arguments)")
        if let index {
            #expect(launch.arguments.indices.contains(index + 1) && launch.arguments[index + 1] == version)
        }
        #expect(launch.environment?["JAMFORMER_PROVIDER_VERSION"] == version)
    }

    @Test("Every export and type list names the bundled version", arguments: [0, 1, 2])
    func everyLaunchIsPinned(providerIndex: Int) async {
        let (provider, version) = Self.providers[providerIndex]
        let launches = Launches()
        let runner = JamformerRunner(tools: .trapRecording { launches.record($0) })
        var tenant = Tenant(name: "Pin", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        if provider == "jamfpro" {
            tenant.connection = .jamfPro
            tenant.jamfProURL = "https://pin.example.invalid"
        }

        await #expect(throws: ToolDoorway.Refused.self) {
            _ = try await runner.listResourceTypes(provider: provider)
        }
        await #expect(throws: ToolDoorway.Refused.self) {
            _ = try await runner.export(tenant: tenant, clientSecret: "secret", provider: provider,
                                        includeResources: ["policy"], includePackageFiles: false,
                                        terraformPath: "/usr/bin/false")
        }

        #expect(launches.all.count == 2)
        for launch in launches.all {
            expectPinned(launch, to: version)
        }
    }

    @Test("A provider without a bundled version never starts jamformer")
    func unknownProviderIsRefused() async {
        let launches = Launches()
        let runner = JamformerRunner(tools: .trapRecording { launches.record($0) })
        await #expect(throws: JamformerRunner.UnknownProvider.self) {
            _ = try await runner.listResourceTypes(provider: "jamfnew")
        }
        #expect(launches.all.isEmpty)
    }

    @Test("The bundled versions are the ones fetch.sh pins")
    func versionsMatchFetchScript() throws {
        let pins = try PinnedVersionTests.fetchPins()
        let expected = [
            "jamfplatform": pins["JAMFPLATFORM_VERSION"],
            "jamfpro": pins["JAMFPRO_VERSION"],
            "jamfprotect": pins["JAMFPROTECT_VERSION"],
        ]
        for (provider, version) in expected {
            let pinned = try #require(version, "fetch.sh pins no version for \(provider)")
            #expect(JamformerRunner.bundledProviderVersion(for: provider) == pinned)
        }
    }

    @Test("A launch is pinned, and adds only HOME, PATH and the app's own TMPDIR", arguments: [0, 1, 2])
    func pinnedLaunchAddsThePin(providerIndex: Int) throws {
        let (provider, version) = Self.providers[providerIndex]
        let arguments = ["-provider", provider, "-terraform-path", "/usr/bin/false"]
        let launch = try JamformerRunner.pinnedLaunch(arguments: arguments,
                                                      environment: ["JAMF_URL": "https://pin.example.invalid"],
                                                      provider: provider)
        #expect(launch.arguments == arguments + ["-provider-version", version])
        #expect(Set(launch.environment.keys) == ["JAMF_URL", "JAMFORMER_PROVIDER_VERSION", "HOME", "PATH", "TMPDIR"])
        #expect(launch.environment["JAMFORMER_PROVIDER_VERSION"] == version)
        #expect(launch.environment["TMPDIR"] == JamformerRunner.toolTemporaryFolder.path)
        #expect(throws: JamformerRunner.UnknownProvider.self) {
            _ = try JamformerRunner.pinnedLaunch(arguments: [], environment: [:], provider: "jamfnew")
        }
    }

    @Test("The helper-type retry keeps every argument and is pinned like the first run")
    func helperRetryIsPinned() throws {
        let first = ["-skip-update-check", "-provider", "jamfplatform", "-include-resources", "macos_configuration_profile",
                     "-terraform-path", "/usr/bin/false", "-output", "/tmp/first",
                     "-query-diagnostics", "/tmp/first-query-diagnostics.ndjson"]
        let retry = JamformerRunner.helperRetryArguments(first, includeResources: ["macos_configuration_profile"],
                                                         outputPath: "/tmp/retry",
                                                         diagnosticsPath: "/tmp/retry-query-diagnostics.ndjson")
        #expect(retry == ["-skip-update-check", "-provider", "jamfplatform",
                          "-include-resources", "macos_configuration_profile category",
                          "-terraform-path", "/usr/bin/false", "-output", "/tmp/retry",
                          "-query-diagnostics", "/tmp/retry-query-diagnostics.ndjson"])
        let launch = try JamformerRunner.pinnedLaunch(arguments: retry, environment: [:], provider: "jamfplatform")
        #expect(launch.arguments.filter { $0 == "-provider-version" }.count == 1)
        #expect(launch.arguments.last == EngineInfo.jamfPlatformProviderVersion)
    }
}

// Since 0.8.0, jamformer writes the query's event stream to the temporary
// folder (not to query_events.json in the output folder); the app reads
// "No resources to query" from the -query-diagnostics file it names itself.

@Suite("jamformer's query diagnostics")
struct JamformerQueryDiagnosticsTests {
    /// What Terraform 1.17.3 writes for a selection with nothing to search
    /// (recorded 2026-12-24); jamformer's diagnostics keep `diagnostic` events.
    static let noResources = """
        {"@level":"info","@message":"Terraform 1.17.3","@module":"terraform.ui","terraform":"1.17.3","type":"version","ui":"1.3"}
        {"@level":"error","@message":"Error: No resources to query","@module":"terraform.ui","diagnostic":{"severity":"error","summary":"No resources to query","detail":"The configuration does not contain any resources that can be queried."},"type":"diagnostic"}
        """

    @Test("A settings-only selection that found nothing to search is retried with the helper type")
    func settingsOnlyIsRetried() {
        #expect(JamformerRunner.needsHelperRetry(exitCode: 1, provider: "jamfplatform",
                                                 includeResources: ["computer_check_in_settings"],
                                                 diagnostics: Self.noResources))
    }

    @Test("No retry after success, for other plugins, with the helper already selected, or without the message")
    func otherRunsAreNotRetried() {
        let settings = ["computer_check_in_settings"]
        #expect(!JamformerRunner.needsHelperRetry(exitCode: 0, provider: "jamfplatform", includeResources: settings,
                                                  diagnostics: Self.noResources))
        #expect(!JamformerRunner.needsHelperRetry(exitCode: 1, provider: "jamfpro", includeResources: settings,
                                                  diagnostics: Self.noResources))
        #expect(!JamformerRunner.needsHelperRetry(exitCode: 1, provider: "jamfplatform",
                                                  includeResources: settings + ["category"], diagnostics: Self.noResources))
        #expect(!JamformerRunner.needsHelperRetry(exitCode: 1, provider: "jamfplatform", includeResources: settings,
                                                  diagnostics: nil))
        let other = #"{"@level":"error","@message":"Error: Unauthorized","diagnostic":{"summary":"Unauthorized"},"type":"diagnostic"}"#
        #expect(!JamformerRunner.needsHelperRetry(exitCode: 1, provider: "jamfplatform", includeResources: settings,
                                                  diagnostics: other))
    }

    @Test("Every export names a diagnostics file of its own, next to its output folder", arguments: ["jamfplatform", "jamfpro"])
    func exportNamesItsDiagnostics(provider: String) async throws {
        let launches = Launches()
        let runner = JamformerRunner(tools: .trapRecording { launches.record($0) })
        var tenant = Tenant(name: "Pin", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        if provider == "jamfpro" {
            tenant.connection = .jamfPro
            tenant.jamfProURL = "https://pin.example.invalid"
        }
        await #expect(throws: ToolDoorway.Refused.self) {
            _ = try await runner.export(tenant: tenant, clientSecret: "fake-secret", provider: provider,
                                        includeResources: ["computer_check_in_settings"], includePackageFiles: false,
                                        terraformPath: "/fake/terraform")
        }
        let launch = try #require(launches.all.first)
        let output = try #require(launch.arguments.firstIndex(of: "-output").map { launch.arguments[$0 + 1] })
        let diagnostics = try #require(launch.arguments.firstIndex(of: "-query-diagnostics").map { launch.arguments[$0 + 1] })
        #expect(diagnostics == JamformerRunner.diagnosticsURL(for: URL(filePath: output)).path)
        #expect(!diagnostics.hasPrefix(output + "/"), "inside the output folder, the diagnostics would be captured")
        #expect(URL(filePath: diagnostics).lastPathComponent.hasPrefix("jamf-deployer-export-"))
    }

    @Test("At launch, query event files left behind are removed; recent exports and other files stay")
    func leftoversAreRemoved() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appending(path: "jd-cleanup-\(UUID().uuidString)")
        let tools = root.appending(path: "jamf-deployer-jamformer")
        try fileManager.createDirectory(at: tools, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let events = tools.appending(path: "jamformer-query-events-123.json")
        let unrelated = tools.appending(path: "terraform-plugin-cache")
        let recentExport = root.appending(path: "jamf-deployer-export-recent")
        let oldExport = root.appending(path: "jamf-deployer-export-old")
        for file in [events, unrelated, recentExport, oldExport] { try Data("x".utf8).write(to: file) }
        try fileManager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: oldExport.path)

        JamformerRunner.removeStaleExports(in: root, toolFolder: tools)

        #expect(!fileManager.fileExists(atPath: events.path))
        #expect(!fileManager.fileExists(atPath: oldExport.path))
        #expect(fileManager.fileExists(atPath: recentExport.path))
        #expect(fileManager.fileExists(atPath: unrelated.path))
    }
}

// Since 0.7.0, jamformer downloads the newest Terraform on every run
// unless it is handed one. The app always hands it the Terraform it
// downloaded with the user's consent and checked against its checksums.

@Suite("jamformer uses the app's own Terraform")
struct JamformerTerraformTests {
    @Test("Every export hands jamformer the app's Terraform", arguments: ["jamfplatform", "jamfpro", "jamfprotect"])
    func exportsNameTheAppsTerraform(provider: String) async {
        let launches = Launches()
        let runner = JamformerRunner(tools: .trapRecording { launches.record($0) })
        var tenant = Tenant(name: "Pin", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        if provider == "jamfpro" {
            tenant.connection = .jamfPro
            tenant.jamfProURL = "https://pin.example.invalid"
        }
        let terraform = "/fake/Application Support/terraform/1.17.3/terraform"
        await #expect(throws: ToolDoorway.Refused.self) {
            _ = try await runner.export(tenant: tenant, clientSecret: "fake-secret", provider: provider,
                                        includeResources: ["policy"], includePackageFiles: false,
                                        terraformPath: terraform)
        }
        let launch = try? #require(launches.all.first)
        let index = launch?.arguments.firstIndex(of: "-terraform-path")
        #expect(index != nil, "an export launched without -terraform-path: jamformer would download Terraform itself")
        if let launch, let index {
            #expect(launch.arguments.indices.contains(index + 1) && launch.arguments[index + 1] == terraform)
        }
    }

    @Test("An export without the app's Terraform never starts jamformer")
    func noTerraformNoLaunch() async {
        let launches = Launches()
        let runner = JamformerRunner(tools: .trapRecording { launches.record($0) })
        let tenant = Tenant(name: "Pin", region: .us, clientID: "client", environmentID: "env", isProduction: false)
        await #expect(throws: JamformerRunner.NoTerraformPath.self) {
            _ = try await runner.export(tenant: tenant, clientSecret: "fake-secret", includeResources: ["policy"],
                                        includePackageFiles: false, terraformPath: "")
        }
        #expect(launches.all.isEmpty)
    }

    @Test("Only the type list, which needs no Terraform, may leave it out")
    func onlyTheTypeListLeavesItOut() throws {
        #expect(throws: JamformerRunner.NoTerraformPath.self) {
            _ = try JamformerRunner.pinnedLaunch(arguments: ["-provider", "jamfplatform", "-output", "/tmp/x"],
                                                 environment: [:], provider: "jamfplatform")
        }
        #expect(throws: JamformerRunner.NoTerraformPath.self) {
            _ = try JamformerRunner.pinnedLaunch(arguments: ["-terraform-path", ""], environment: [:], provider: "jamfplatform")
        }
        _ = try JamformerRunner.pinnedLaunch(arguments: ["-skip-update-check", "-list-resources", "-provider", "jamfplatform"],
                                             environment: [:], provider: "jamfplatform")
    }
}

@Suite("A failed export's output, masked")
struct JamformerFailureOutputTests {
    @Test func secretsAndTokensAreMasked() {
        let lines = [
            "Verifying authentication...",
            "terraform init failed: client_secret=s3cr3t-value-123",
            "Authorization: Bearer abc.def.ghi",
            "echoed s3cr3t-value-123 back",
        ]
        let masked = JamformerRunner.maskedOutput(lines, secrets: ["s3cr3t-value-123"])
        #expect(masked.count == lines.count)
        #expect(masked[0] == "Verifying authentication...")
        #expect(masked.allSatisfy { !$0.contains("s3cr3t-value-123") })
        #expect(!masked[2].contains("abc.def.ghi"))
    }

    @Test("The percent-encoded form is masked too")
    func encodedSecretIsMasked() {
        let secret = "pa+ss/wo=rd"
        let masked = JamformerRunner.maskedOutput(["GET /login?u=admin&x=pa%2Bss%2Fwo%3Drd failed", "typed pa+ss/wo=rd"],
                                                  secrets: [secret])
        #expect(masked.allSatisfy { !$0.contains("pa%2Bss%2Fwo%3Drd") && !$0.contains(secret) })
    }

    @Test("Longer secrets go first, so none leaves part of another behind")
    func longestFirst() {
        let masked = JamformerRunner.maskedOutput(["echo fake-secret-long"], secrets: ["fake", "fake-secret-long"])
        #expect(masked == ["echo ••••••"])
    }

    @Test("Secrets shorter than 4 characters aren't looked for")
    func shortSecretsAreLeftOut() {
        #expect(JamformerRunner.maskedOutput(["abc xyz"], secrets: ["abc", ""]) == ["abc xyz"])
        #expect(JamformerRunner.maskedOutput(["abcd xyz"], secrets: ["abcd"]) == ["•••••• xyz"])
    }
}

@Suite("Terraform downloads match the pinned checksums")
struct TerraformChecksumTests {
    @Test("Both architectures the app downloads have a pinned SHA-256")
    func everyArchitectureIsPinned() {
        #expect(Set(TerraformManager.pinnedChecksums.keys) == ["arm64", "amd64"])
        for checksum in TerraformManager.pinnedChecksums.values {
            #expect(checksum.count == 64 && checksum.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        }
        #expect(TerraformManager.pinnedChecksums["arm64"] != TerraformManager.pinnedChecksums["amd64"])
    }

    @Test("A download is refused unless it matches the pin and HashiCorp's list")
    func downloadNeedsBothChecksums() throws {
        let zip = Data("not really terraform".utf8)
        let name = "terraform_\(TerraformManager.pinnedVersion)_darwin_arm64.zip"
        let actual = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        let other = String(repeating: "0", count: 64)
        func sums(_ checksum: String, for file: String = name) -> Data {
            Data("\(other)  terraform_\(TerraformManager.pinnedVersion)_darwin_amd64.zip\n\(checksum)  \(file)\n".utf8)
        }
        // both agree
        try TerraformManager.verify(zip, named: name, sums: sums(actual), pinned: actual)
        // HashiCorp's list agrees, the pin doesn't (or there is none)
        #expect(throws: TerraformManager.TerraformError.pinnedChecksumMismatch) {
            try TerraformManager.verify(zip, named: name, sums: sums(actual), pinned: other)
        }
        #expect(throws: TerraformManager.TerraformError.pinnedChecksumMismatch) {
            try TerraformManager.verify(zip, named: name, sums: sums(actual), pinned: nil)
        }
        // the pin agrees, HashiCorp's list doesn't, or doesn't list the file
        #expect(throws: TerraformManager.TerraformError.checksumMismatch) {
            try TerraformManager.verify(zip, named: name, sums: sums(other), pinned: actual)
        }
        #expect(throws: TerraformManager.TerraformError.checksumMismatch) {
            try TerraformManager.verify(zip, named: name, sums: sums(actual, for: "x" + name), pinned: actual)
        }
        // the real pin refuses anything that isn't the real archive
        #expect(throws: TerraformManager.TerraformError.pinnedChecksumMismatch) {
            try TerraformManager.verify(zip, named: name, sums: sums(actual),
                                        pinned: TerraformManager.pinnedChecksums["arm64"])
        }
    }
}
