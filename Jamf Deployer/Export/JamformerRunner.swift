import Foundation
import JamfDeployerCore
import JTKit

/// Runs the bundled jamformer as a child process for Export, Adopt and
/// Clone. Credentials go in as environment variables only; the secret scan
/// is never skipped and its findings are surfaced in the app, as locations
/// only: the scanned text never reaches a screen or a log.
actor JamformerRunner {
    struct ResourceType: Sendable, Identifiable, Hashable {
        /// The -include-resources filter key (e.g. "policy").
        var filterKey: String
        /// The Terraform type (e.g. "jamfplatform_pro_policy").
        var terraformType: String
        var id: String { filterKey }
    }

    struct ExportResult: Sendable {
        var outputURL: URL
        /// Output lines, without the secret scan's scanned text.
        var logLines: [String]
        /// What the secret scan reported (empty = clean).
        var secretFindings: [JamformerSecretFinding]
        /// The findings tied to the exported objects holding them.
        var secretObjects: [SecretObjectFinding] = []
        var exitCode: Int32
    }

    /// A provider jamformer has no bundled engine plugin for.
    struct UnknownProvider: LocalizedError {
        let provider: String
        var errorDescription: String? { "The exporter can’t run for “\(provider)”: no built-in version of it." }
    }

    /// An export launch without the app's own Terraform: jamformer would
    /// download the newest Terraform itself, unverified and without consent.
    struct NoTerraformPath: LocalizedError {
        var errorDescription: String? { "The exporter can’t run without the Terraform the app downloaded. Download it again, then try again." }
    }

    private let jamformerURL: URL

    /// The doorway jamformer is started through; demo mode's never starts it.
    private let tools: ToolDoorway

    init(tools: ToolDoorway) {
        self.tools = tools
        self.jamformerURL = EngineLocator.locateTool("Vendor/jamformer/jamformer")
    }

    /// Object types the exporter supports, for the checklist UI.
    func listResourceTypes(provider: String) async throws -> [ResourceType] {
        let output = try await run(
            arguments: ["-skip-update-check", "-list-resources", "-provider", provider],
            provider: provider,
            environment: [:]
        )
        var types: [ResourceType] = []
        for line in output.logLines {
            let columns = line.split(separator: " ", omittingEmptySubsequences: true)
            guard columns.count >= 2,
                  ["jamfplatform_", "jamfprotect_", "jamfpro_"].contains(where: { columns[1].hasPrefix($0) }),
                  !line.contains("FILTER KEY")
            else { continue }
            types.append(ResourceType(filterKey: String(columns[0]), terraformType: String(columns[1])))
        }
        return types
    }

    /// The temporary folder jamformer (and the Terraform it starts) gets as
    /// its `TMPDIR`. Since 0.8.0 jamformer keeps the raw `terraform query`
    /// event stream there, as `jamformer-query-events-*.json`, and deletes it
    /// when it ends; a run that is killed (the app quit during an export)
    /// leaves it behind, and it holds every object read, secrets included.
    /// A folder of the app's own, so the cleanup at launch never touches a
    /// file of a jamformer the user runs themselves.
    nonisolated static var toolTemporaryFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "jamf-deployer-jamformer", directoryHint: .isDirectory)
    }

    /// Removes export folders older than a day from the temporary
    /// directory (each holds a copy of the provider download), and every
    /// query event file a jamformer run left behind. Runs at launch, when
    /// no export of this app is running.
    nonisolated static func removeStaleExports(in temporary: URL = FileManager.default.temporaryDirectory,
                                               toolFolder: URL = toolTemporaryFolder) {
        let fileManager = FileManager.default
        let cutoff = Date.now.addingTimeInterval(-86_400)
        if let entries = try? fileManager.contentsOfDirectory(
            at: temporary, includingPropertiesForKeys: [.contentModificationDateKey]
        ) {
            for entry in entries where entry.lastPathComponent.hasPrefix("jamf-deployer-export-") {
                let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < cutoff {
                    try? fileManager.removeItem(at: entry)
                }
            }
        }
        if let entries = try? fileManager.contentsOfDirectory(at: toolFolder, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix("jamformer-query-events-") {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    /// Where a run's `-query-diagnostics` go: next to its output folder (not
    /// inside it, where they would become part of the capture), with the same
    /// prefix, so the cleanup at launch also finds one a run left behind.
    /// The diagnostics hold no object contents: jamformer keeps only
    /// diagnostics, log lines and list markers.
    nonisolated static func diagnosticsURL(for outputURL: URL) -> URL {
        outputURL.deletingLastPathComponent().appending(path: outputURL.lastPathComponent + "-query-diagnostics.ndjson")
    }

    /// Whether a failed run is the settings-only case: the exporter always
    /// runs a search phase, and with nothing searchable selected Terraform
    /// stops with "No resources to query", which jamformer (since 0.8.0)
    /// writes to the `-query-diagnostics` file, not into the output folder.
    nonisolated static func needsHelperRetry(exitCode: Int32, provider: String, includeResources: [String],
                                             diagnostics: String?) -> Bool {
        guard exitCode != 0, provider == "jamfplatform", !includeResources.contains("category"),
              let diagnostics else { return false }
        return diagnostics.split(whereSeparator: \.isNewline).contains { line in
            line.contains("\"type\":\"diagnostic\"") && line.contains("No resources to query")
        }
    }

    /// Exports the chosen object types into a fresh temp folder.
    /// `onLine` receives each output line as it happens, for live progress.
    func export(
        tenant: Tenant,
        clientSecret: String,
        provider: String = "jamfplatform",
        includeResources: [String],
        includePackageFiles: Bool,
        skipImportBlocks: Bool = false,
        terraformPath: String,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ExportResult {
        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: "jamf-deployer-export-\(UUID().uuidString)")

        let diagnosticsURL = Self.diagnosticsURL(for: outputURL)
        var arguments = [
            "-skip-update-check",
            "-provider", provider,
            "-include-resources", includeResources.joined(separator: " "),
            "-terraform-path", terraformPath,
            "-output", outputURL.path,
            "-query-diagnostics", diagnosticsURL.path,
        ]
        if !includePackageFiles {
            arguments.append("-skip-package-downloads")
        }
        if skipImportBlocks {
            arguments.append("-skip-import-blocks")
        }

        var environment: [String: String]
        if provider == "jamfprotect" {
            // Protect exports authenticate against the Protect console.
            environment = [
                "JAMF_URL": tenant.protectURL ?? "",
                "JAMF_CLIENT_ID": tenant.protectClientID ?? "",
                "JAMF_CLIENT_SECRET": clientSecret,
            ]
        } else if provider == "jamfpro" {
            // Jamf Pro API exports talk to the instance itself.
            environment = ["JAMF_URL": JamfAPIConfiguration.instanceURL(tenant.jamfProURL ?? "")?.absoluteString ?? ""]
            switch tenant.jamfProAuth ?? .apiClient {
            case .apiClient:
                environment["JAMF_CLIENT_ID"] = tenant.engineerClientID
                environment["JAMF_CLIENT_SECRET"] = clientSecret
            case .userAccount:
                environment["JAMF_USERNAME"] = tenant.engineerClientID
                environment["JAMF_PASSWORD"] = clientSecret
            }
        } else {
            environment = [
                "JAMF_URL": tenant.region.gatewayURL.absoluteString,
                "JAMF_CLIENT_ID": tenant.engineerClientID,
                "JAMF_CLIENT_SECRET": clientSecret,
            ]
            switch tenant.apiScope {
            case .environment: environment["JAMF_ENVIRONMENT_ID"] = tenant.scopeID
            case .tenant: environment["JAMF_TENANT_ID"] = tenant.scopeID
            }
        }

        // Progress lines are masked as the failure screen's are, so nothing
        // shown live is hidden only afterwards.
        var maskedOnLine: (@Sendable (String) -> Void)?
        if let show = onLine {
            maskedOnLine = { @Sendable line in
                show(Self.maskedOutput([line], secrets: [clientSecret]).first ?? "")
            }
        }
        let onLine = maskedOnLine

        var result = try await run(arguments: arguments, provider: provider, environment: environment, onLine: onLine)
        result.outputURL = outputURL
        let diagnostics = try? String(contentsOf: diagnosticsURL, encoding: .utf8)
        try? FileManager.default.removeItem(at: diagnosticsURL)

        // The exporter always runs a search phase, but settings-style types
        // have nothing to search; a selection with only those fails with
        // "No resources to query". Retry with a small searchable helper type
        // and drop its files from the result.
        if Self.needsHelperRetry(exitCode: result.exitCode, provider: provider, includeResources: includeResources,
                                 diagnostics: diagnostics) {
            onLine?("The selected types have no searchable objects — retrying with a helper type.")
            let retryURL = FileManager.default.temporaryDirectory
                .appending(path: "jamf-deployer-export-\(UUID().uuidString)")
            let retryDiagnostics = Self.diagnosticsURL(for: retryURL)
            let retryArguments = Self.helperRetryArguments(arguments, includeResources: includeResources,
                                                           outputPath: retryURL.path,
                                                           diagnosticsPath: retryDiagnostics.path)
            try? FileManager.default.removeItem(at: outputURL)
            result = try await run(arguments: retryArguments, provider: provider, environment: environment, onLine: onLine)
            try? FileManager.default.removeItem(at: retryDiagnostics)
            result.outputURL = retryURL
            for file in ["pro_category.tf", "pro_category_import.tf"] {
                try? FileManager.default.removeItem(at: retryURL.appending(path: file))
            }
        }
        result.secretObjects = SecretScan.objectFindings(result.secretFindings.map(\.location), in: result.outputURL)
        return result
    }

    /// The engine plugin version jamformer must use for `provider`: always
    /// the bundled one. Left to itself, jamformer downloads the newest
    /// plugin, whose attribute names the bundled engine may not know yet.
    nonisolated static func bundledProviderVersion(for provider: String) -> String? {
        switch provider {
        case "jamfplatform": EngineInfo.jamfPlatformProviderVersion
        case "jamfpro": EngineInfo.jamfProProviderVersion
        case "jamfprotect": EngineInfo.jamfProtectProviderVersion
        default: nil
        }
    }

    /// The arguments of the retry with the `category` helper type, written
    /// to `outputPath`; pinned again by `run`, like every launch.
    nonisolated static func helperRetryArguments(_ arguments: [String], includeResources: [String],
                                                 outputPath: String, diagnosticsPath: String? = nil) -> [String] {
        var retry = arguments
        if let index = retry.firstIndex(of: "-include-resources"), retry.indices.contains(index + 1) {
            retry[index + 1] = (includeResources + ["category"]).joined(separator: " ")
        }
        if let index = retry.firstIndex(of: "-output"), retry.indices.contains(index + 1) {
            retry[index + 1] = outputPath
        }
        if let diagnosticsPath, let index = retry.firstIndex(of: "-query-diagnostics"), retry.indices.contains(index + 1) {
            retry[index + 1] = diagnosticsPath
        }
        return retry
    }

    /// A launch's arguments and environment, pinned to the bundled plugin
    /// version of `provider` (as an argument and in the environment), with
    /// only `HOME`, `PATH` and `TMPDIR` (the app's own folder,
    /// `toolTemporaryFolder`) added. Every launch but the type list needs
    /// Terraform and must name the app's own: without `-terraform-path`,
    /// jamformer (since 0.7.0) downloads the newest Terraform on every run.
    /// - Throws: `UnknownProvider` when the provider has no bundled version,
    ///   `NoTerraformPath` when an export names no Terraform.
    nonisolated static func pinnedLaunch(arguments: [String], environment: [String: String],
                                         provider: String) throws -> (arguments: [String], environment: [String: String]) {
        guard let version = bundledProviderVersion(for: provider) else {
            throw UnknownProvider(provider: provider)
        }
        if !arguments.contains("-list-resources") {
            guard let index = arguments.firstIndex(of: "-terraform-path"),
                  arguments.indices.contains(index + 1), !arguments[index + 1].isEmpty
            else { throw NoTerraformPath() }
        }
        var fullEnvironment = environment
        fullEnvironment["JAMFORMER_PROVIDER_VERSION"] = version
        fullEnvironment["HOME"] = NSHomeDirectory()
        fullEnvironment["PATH"] = "/usr/bin:/bin"
        fullEnvironment["TMPDIR"] = toolTemporaryFolder.path
        return (arguments + ["-provider-version", version], fullEnvironment)
    }

    /// Every jamformer launch goes through here, pinned by `pinnedLaunch`.
    private func run(
        arguments: [String],
        provider: String,
        environment: [String: String],
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ExportResult {
        let launch = try Self.pinnedLaunch(arguments: arguments, environment: environment, provider: provider)
        // jamformer's temporary files fail to be created in a folder that isn't there.
        try? FileManager.default.createDirectory(at: Self.toolTemporaryFolder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let process = try tools.process(.jamformer, executable: jamformerURL, arguments: launch.arguments,
                                        environment: launch.environment)

        let stdout = Pipe()
        let stderr = Pipe()
        // No stdin: a TTY here (dev runs from Xcode) switches child tools into
        // interactive mode and they block waiting for input.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        let terminated = EngineRunner.installTerminationWait(process)
        try process.run()

        // Drain stderr concurrently so neither pipe can fill and deadlock —
        // and stream it: the exporter reports errors there.
        let stderrHandle = stderr.fileHandleForReading
        // Every line keeps its place (blank ones too: the secret scan's
        // report has blank lines inside it); what is shown or logged has the
        // scanned text removed.
        let stderrTask = Task<[String], Never> {
            var collected: [String] = []
            for await line in EngineRunner.lines(from: stderrHandle) {
                let clean = Self.stripTerminalNoise(line)
                collected.append(clean)
                if !clean.isEmpty { onLine?(SecretScan.withoutScannedText(clean)) }
            }
            return collected
        }

        var lines: [String] = []
        for await line in EngineRunner.lines(from: stdout.fileHandleForReading) {
            let clean = Self.stripTerminalNoise(line)
            lines.append(clean)
            if !clean.isEmpty { onLine?(SecretScan.withoutScannedText(clean)) }
        }
        lines.append(contentsOf: await stderrTask.value)
        await EngineRunner.awaitTermination(terminated)

        return Self.result(lines: lines, exitCode: process.terminationStatus)
    }

    /// The result of one run from its output lines: the gitleaks-based
    /// scan is always on, so its report is read here; the lines kept for
    /// the log lose the scanned text.
    nonisolated static func result(lines: [String], exitCode: Int32) -> ExportResult {
        ExportResult(
            outputURL: URL(filePath: "/"),
            logLines: lines.filter { !$0.isEmpty }.map(SecretScan.withoutScannedText),
            secretFindings: SecretScan.parseJamformerReport(lines),
            exitCode: exitCode
        )
    }

    /// A run's output as the Activity Log and a failure screen show it:
    /// besides the secret scan's scanned text (already gone from
    /// `logLines`), JTKit's redaction hides credentials and tokens, and the
    /// run's own secrets are masked wherever they appear, as typed and
    /// percent-encoded, longest first (as JTKit's redaction of known
    /// secrets does), so a shorter secret inside a longer one can't leave
    /// part of it. Secrets shorter than 4 characters are left out: masking
    /// them would hide ordinary words.
    nonisolated static func maskedOutput(_ lines: [String], secrets: [String]) -> [String] {
        let secrets = Array(Set(secrets.filter { $0.count >= 4 })).sorted { $0.count > $1.count }
        return lines.map { line in
            var text = Redaction.text(line)
            for secret in secrets {
                text = text.replacingOccurrences(of: secret, with: "••••••")
                let encoded = percentEncoded(secret)
                if encoded != secret { text = text.replacingOccurrences(of: encoded, with: "••••••") }
            }
            return text
        }
    }

    /// The form a value takes in a URL or form body: everything but
    /// letters, digits and `-._~` percent-encoded, as JTKit encodes forms.
    nonisolated static func percentEncoded(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Removes terminal control sequences and progress-bar junk. The
    /// exporter renders animated progress with full CSI sequences (cursor
    /// movement, 24-bit colors) and carriage-return redraws; after
    /// stripping, pure drawing lines reduce to nothing and are dropped.
    nonisolated static func stripTerminalNoise(_ line: String) -> String {
        var text = line
        // Complete CSI sequences, any final byte (colors, cursor, erase).
        text = text.replacingOccurrences(
            of: #"\u{1B}\[[0-9;?]*[@-~]"#, with: "", options: .regularExpression)
        // Orphaned sequence bodies whose ESC byte was lost in line splitting.
        text = text.replacingOccurrences(
            of: #"\[\?[0-9;]*[a-zA-Z]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"\[[0-9]{1,3}(;[0-9]{1,3})*[a-zA-Z]"#, with: "", options: .regularExpression)
        // Stray escapes and carriage returns.
        text = text.replacingOccurrences(of: "\u{1B}", with: "")
        text = text.replacingOccurrences(of: "\r", with: " ")
        // Progress bars reduce to box-drawing glyphs and whitespace.
        let drawing = text.unicodeScalars.allSatisfy {
            $0.properties.isWhitespace || ($0.value >= 0x2500 && $0.value <= 0x259F)
        }
        if drawing { return "" }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
