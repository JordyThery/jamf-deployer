import Foundation
import CryptoKit
import JTKit

/// Downloads and manages the Terraform binary jamformer needs for exports.
///
/// Terraform is BSL-licensed, so it is never bundled or redistributed: the
/// app downloads it from HashiCorp on first export, after explicit consent,
/// checks it against the checksum pinned here and HashiCorp's published
/// one, and keeps it in Application Support.
/// Everything that writes to tenants still runs on the bundled OpenTofu.
@Observable
final class TerraformManager {
    static let pinnedVersion = "1.17.3"

    /// SHA-256 of each archive the app downloads, by architecture. Taken
    /// from HashiCorp's SHA256SUMS, whose PGP signature was checked against
    /// HashiCorp's key (C874 011F 0AB4 0511 0D02 1055 3436 5D94 72D7 468F),
    /// and from hashing the archives themselves. Change them with the version.
    static let pinnedChecksums = [
        "arm64": "1ec818694f4905a016f34daf131ea6e8a058d1c8fb031eca3b63a19d1f22d184",
        "amd64": "f5dc415ff9368b0856f3c97c90191bf4715f9f9cfcbd6e9c9926515cd1f9f2c4",
    ]

    enum Status: Equatable {
        case notInstalled
        case downloading
        case installed(URL)
        case failed(String)
    }

    private(set) var status: Status = .notInstalled

    private var installURL: URL {
        AppFiles.url("terraform/\(Self.pinnedVersion)/terraform")
    }

    init() {
        // Under the live-check switch a copy downloaded earlier is only
        // read from its usual place; a new download goes to the run's folder.
        let usual = AppFiles.usualURL("terraform/\(Self.pinnedVersion)/terraform")
        if FileManager.default.isExecutableFile(atPath: installURL.path) {
            status = .installed(installURL)
        } else if LiveLaunch.isSwitched, FileManager.default.isExecutableFile(atPath: usual.path) {
            status = .installed(usual)
        }
    }

    var binaryURL: URL? {
        if case .installed(let url) = status { return url }
        return nil
    }

    /// Call only after the user consented in the export UI.
    func downloadIfNeeded() async {
        if case .installed = status { return }
        if case .downloading = status { return }
        status = .downloading

        let version = Self.pinnedVersion
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "amd64"
        #endif
        let base = "https://releases.hashicorp.com/terraform/\(version)"
        let zipName = "terraform_\(version)_darwin_\(architecture).zip"

        do {
            let (sumsData, sumsResponse) = try await URLSession.shared.data(
                from: URL(string: "\(base)/terraform_\(version)_SHA256SUMS")!
            )
            let (zipData, zipResponse) = try await URLSession.shared.data(
                from: URL(string: "\(base)/\(zipName)")!
            )
            guard (sumsResponse as? HTTPURLResponse)?.statusCode == 200,
                  (zipResponse as? HTTPURLResponse)?.statusCode == 200 else {
                throw TerraformError.downloadFailed
            }

            try Self.verify(zipData, named: zipName, sums: sumsData, pinned: Self.pinnedChecksums[architecture])

            // Unpack with the system unzip into place.
            let staging = FileManager.default.temporaryDirectory
                .appending(path: "jamf-deployer-terraform-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let zipURL = staging.appending(path: zipName)
            try zipData.write(to: zipURL)

            // Off the main actor: the archive is large, and the window
            // shouldn't stall while it unpacks.
            let unpacked = try await Task.detached {
                let unzip = Process()
                unzip.standardInput = FileHandle.nullDevice
                unzip.executableURL = URL(filePath: "/usr/bin/unzip")
                unzip.arguments = ["-oq", zipURL.path, "-d", staging.path]
                try unzip.run()
                unzip.waitUntilExit()
                return unzip.terminationStatus == 0
            }.value
            guard unpacked else { throw TerraformError.unpackFailed }

            try FileManager.default.createDirectory(
                at: installURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(at: installURL)
            try FileManager.default.moveItem(at: staging.appending(path: "terraform"), to: installURL)
            try? FileManager.default.removeItem(at: staging)

            status = .installed(installURL)
        } catch {
            status = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Refuses an archive unless its SHA-256 matches both the checksum
    /// pinned in the app and the one HashiCorp publishes for it.
    nonisolated static func verify(_ zip: Data, named zipName: String, sums: Data, pinned: String?) throws {
        let actual = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        guard let pinned, actual == pinned.lowercased() else { throw TerraformError.pinnedChecksumMismatch }
        let published = String(decoding: sums, as: UTF8.self)
            .split(separator: "\n")
            .first { $0.split(separator: " ").last.map(String.init) == zipName }?
            .split(separator: " ").first.map(String.init)
        guard published == actual else { throw TerraformError.checksumMismatch }
    }

    nonisolated enum TerraformError: LocalizedError, Equatable {
        case downloadFailed
        case pinnedChecksumMismatch
        case checksumMismatch
        case unpackFailed

        var errorDescription: String? {
            switch self {
            case .downloadFailed:
                "Terraform couldn’t be downloaded from HashiCorp. Check your connection and try again."
            case .pinnedChecksumMismatch:
                "The downloaded Terraform didn’t match the checksum built into Jamf Deployer, so it was discarded."
            case .checksumMismatch:
                "The downloaded Terraform didn’t match its published checksum, so it was discarded."
            case .unpackFailed:
                "The Terraform download couldn’t be unpacked."
            }
        }
    }
}
