import Foundation
import Testing
import JamfDeployerCore
import JTKit
@testable import Jamf_Deployer

/// The README's Permissions tables against the code: the preflight's
/// permission checks (connecting and Test Connection), the wizard's list,
/// the built-in blocks' block.json and the capture upload permission. Day 0
/// and the group pickers name their privileges inline in each request, so
/// they are listed here as exceptions.
@MainActor
@Suite("README permissions tables")
struct ReadmePermissionsTests {
    static var repoRoot: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    struct Row {
        var permission: String
        var neededFor: String
        var endpoint: String
        var isRequired: Bool { neededFor.hasPrefix("**Required.**") }
    }

    /// The rows of each `###` table in the README's "## Permissions"
    /// section, by heading.
    static func tables() throws -> [String: [Row]] {
        let text = try String(contentsOf: repoRoot.appending(path: "README.md"), encoding: .utf8)
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(of: "## Permissions") else { return [:] }
        var tables: [String: [Row]] = [:]
        var heading: String?
        for line in lines[(start + 1)...] {
            if line.hasPrefix("## ") { break }
            if line.hasPrefix("### ") { heading = String(line.dropFirst(4)); continue }
            guard let heading, line.hasPrefix("|"), !line.hasPrefix("|---"), !line.hasPrefix("| Permission |") else { continue }
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .dropFirst().dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
            #expect(cells.count == 3, "Not three columns: \(line)")
            guard cells.count == 3 else { continue }
            tables[heading, default: []].append(Row(permission: cells[0], neededFor: cells[1], endpoint: cells[2]))
        }
        return tables
    }

    /// Platform scopes in backticks, e.g. `categories:read`.
    static func scopes(in cell: String) -> Set<String> {
        Set(cell.matches(of: /`([a-z0-9-]+:(?:create|read|update|delete|deploy|execute))`/).map { String($0.1) })
    }

    static func builtInBlocks() throws -> [BlockMetadata] {
        let blocks = repoRoot.appending(path: "Catalog/blocks")
        return try FileManager.default.contentsOfDirectory(at: blocks, includingPropertiesForKeys: nil)
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: "block.json").path) }
            .map { try JSONDecoder().decode(BlockMetadata.self, from: Data(contentsOf: $0.appending(path: "block.json"))) }
    }

    @Test("Every table is well-formed, required rows first")
    func wellFormed() throws {
        let tables = try Self.tables()
        #expect(Set(tables.keys) == ["Jamf Platform API", "Jamf Pro API", "Jamf Protect API client"])
        for (heading, rows) in tables {
            #expect(!rows.isEmpty, "\(heading) has no rows")
            for row in rows {
                #expect(row.isRequired || row.neededFor.hasPrefix("Optional."), "\(heading): \(row.permission)")
                #expect(row.endpoint.hasPrefix("`") && row.endpoint.contains(" "), "\(heading): \(row.permission)")
            }
            let firstOptional = rows.firstIndex { !$0.isRequired } ?? rows.count
            #expect(rows[firstOptional...].allSatisfy { !$0.isRequired }, "\(heading): a required row after an optional one")
        }
    }

    @Test("The Jamf Platform API table matches the code")
    func platformTable() throws {
        let rows = try #require(try Self.tables()["Jamf Platform API"])
        for row in rows {
            #expect(!Self.scopes(in: row.permission).isEmpty, "No scope in \(row.permission)")
        }
        let inTable = rows.reduce(into: Set<String>()) { $0.formUnion(Self.scopes(in: $1.permission)) }
        let required = rows.filter(\.isRequired).reduce(into: Set<String>()) { $0.formUnion(Self.scopes(in: $1.permission)) }

        // Over the Platform API listing categories needs self-service:read too.
        let checked = Set(PreflightService.permissionChecks.flatMap(PreflightService.platformChecks).map(\.permission))
        let fromCode = checked
            .union(ConnectTenantWizard.requiredPermissions)
            .union(try Self.builtInBlocks().flatMap(\.permissions))
            .union([BlockCapture.jamfCloudUploadPermission])
        // Named inline as Jamf Pro privileges in Day0Service (each mapped
        // to its Jamf Account capability with Jamf's permissions map); no
        // list of their own in the code.
        let exceptions: Set<String> = [
            "jss-url:read",                                // Read JSS URL
            "self-service:create",                         // Self Service branding
            "sso-settings:read",                           // Read SSO Settings
            "jamf-protect-deployments:read",               // Read Jamf Protect Settings/Deployments
            "jamf-protect-deployments:update",             // Update Jamf Protect Settings
            "device-enrollment-program-instances:create",  // ADE token upload
            "volume-purchasing-locations:create",          // Apps and Books token upload
        ]

        #expect(fromCode.subtracting(inTable).isEmpty, "Missing from the README: \(fromCode.subtracting(inTable).sorted())")
        let unknown = inTable.subtracting(fromCode).subtracting(exceptions)
        #expect(unknown.isEmpty, "In the README but not in the code: \(unknown.sorted())")
        #expect(required == checked, "Required rows aren't the preflight's checks")
    }

    @Test("The Jamf Pro API table matches the code")
    func jamfProTable() throws {
        let rows = try #require(try Self.tables()["Jamf Pro API"])
        func names(_ rows: [Row]) -> Set<String> {
            Set(rows.flatMap { $0.permission.components(separatedBy: ", ") })
        }
        let inTable = names(rows)
        let required = names(rows.filter(\.isRequired))

        let checked = Set(PreflightService.jamfProPrivileges)
        let fromCode = checked.union(try Self.builtInBlocks().flatMap(\.jamfProPermissions))
        // Named inline in Day0Service and ExistingObjectService requests.
        let exceptions = Set([
            JamfPro.Privilege.readSmartComputerGroups, .readStaticComputerGroups,
            .readSmartMobileDeviceGroups, .readStaticMobileDeviceGroups,
            .readJSSURL,
            .readSelfServiceBrandingConfiguration, .createSelfServiceBrandingConfiguration,
            .readSSOSettings,
            .readJamfProtectSettings, .readJamfProtectDeployments, .updateJamfProtectSettings,
            .createDeviceEnrollmentProgramInstances, .createVolumePurchasingLocations,
        ].map(\.rawValue))

        #expect(fromCode.subtracting(inTable).isEmpty, "Missing from the README: \(fromCode.subtracting(inTable).sorted())")
        let unknown = inTable.subtracting(fromCode).subtracting(exceptions)
        #expect(unknown.isEmpty, "In the README but not in the code: \(unknown.sorted())")
        #expect(required == checked, "Required rows aren't the preflight's checks")
    }
}
