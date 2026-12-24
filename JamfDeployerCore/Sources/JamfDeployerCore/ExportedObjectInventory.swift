import Foundation

/// The objects inside a jamformer export, so the user can pick specific
/// objects (not just types) for capture, adopt and clone.
public nonisolated struct ExportedObject: Sendable, Identifiable, Hashable {
    /// "jamfplatform_pro_policy.jd_install_rosetta_2"
    public var address: String
    public var resourceType: String
    public var terraformName: String
    /// Human name pulled from name/display_name/title where present.
    public var displayName: String
    public var fileName: String
    /// True when the object carries a "Managed by Jamf Deployer" tag —
    /// it was created by a building block, not hand-configured.
    public var hasProvenanceTag: Bool

    public var id: String { address }
}

/// Scans and prunes exported configuration by whole resource blocks.
/// This is file surgery, not configuration parsing, but what `prune`,
/// `protectOmittedSections` and the capture write back is what deploys: they
/// split with `checkedTopLevelBlocks` and stop rather than lose a line.
public nonisolated enum ExportedObjectInventory {
    public static func scan(directory: URL) throws -> [ExportedObject] {
        var objects: [ExportedObject] = []
        for file in try configurationFiles(in: directory) {
            let text = try String(contentsOf: file, encoding: .utf8)
            for block in resourceBlocks(in: text) {
                guard let header = block.split(separator: "\n").first,
                      let match = header.firstMatch(of: /^resource\s+"([a-z0-9_]+)"\s+"([A-Za-z0-9_-]+)"/)
                else { continue }
                let type = String(match.1)
                let name = String(match.2)
                objects.append(ExportedObject(
                    address: "\(type).\(name)",
                    resourceType: type,
                    terraformName: name,
                    displayName: displayName(in: block) ?? name,
                    fileName: file.lastPathComponent,
                    hasProvenanceTag: block.contains("Managed by Jamf Deployer")
                ))
            }
        }
        return objects.sorted { $0.displayName < $1.displayName }
    }

    /// Whether a folder's configuration declares any resource — `removed`
    /// and `import` blocks alone manage nothing.
    public static func containsResources(directory: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.contains { file in
            guard file.pathExtension == "tf",
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return text.contains(/(?m)^resource\s+"/)
        }
    }

    /// Objects in an export the app cannot manage, with the reason: those
    /// referencing values Jamf never exports (tokens, passwords — variables
    /// with neither a default nor a tfvars value) and types the provider
    /// cannot express as exported. Adopting them would break the preview.
    /// Enrollment invitations are tenant-specific and cannot be managed as exported.
    static let invitationTypes: Set<String> = [
        "jamfplatform_pro_computer_invitation", "jamfplatform_pro_mobile_device_invitation",
        "jamfpro_computer_invitation", "jamfpro_mobile_device_invitation",
    ]

    public static func unmanageable(directory: URL) -> [String: String] {
        let declarations = BlockCapture.parseVariableDeclarations(at: directory.appending(path: "variables.tf"))
        let values = BlockCapture.parseTfvarsValues(at: directory.appending(path: "terraform.tfvars"))
        func hasValue(_ name: String) -> Bool {
            if values[name] != nil { return true }
            return declarations[name]?.range(of: #"(?m)^\s*default\s*="#, options: .regularExpression) != nil
        }
        var result: [String: String] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "tf" && !file.lastPathComponent.hasSuffix("_import.tf") {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for block in topLevelBlocks(in: text) {
                guard let header = block.firstMatch(of: /resource\s+"([a-z0-9_]+)"\s+"([A-Za-z0-9_-]+)"/) else { continue }
                let address = "\(header.1).\(header.2)"
                if Self.invitationTypes.contains(String(header.1)) {
                    result[address] = "enrollment invitations can’t be managed as exported"
                    continue
                }
                let missing = block.matches(of: /var\.([a-zA-Z0-9_]+)/).map { String($0.1) }.filter { !hasValue($0) }
                if !missing.isEmpty {
                    result[address] = "Jamf doesn’t export its secret values (tokens, passwords)"
                }
            }
        }
        return result
    }

    /// Replaces `var.NAME` references whose value the export supplies
    /// (terraform.tfvars, or a declared default) with that value, so adopted
    /// configuration stands alone once the export's variables.tf is dropped.
    /// Sensitive variables are never inlined: they stay variables, and
    /// `sensitiveVariables` hands their values to the Keychain.
    public static func inlineVariables(directory: URL) throws {
        let declarations = BlockCapture.parseVariableDeclarations(at: directory.appending(path: "variables.tf"))
        let values = BlockCapture.parseTfvarsValues(at: directory.appending(path: "terraform.tfvars"))
        let sensitive = Set(declarations.filter { isSensitive($0.value) }.keys)
        var literal: [String: String] = [:]
        for (name, declaration) in declarations where !sensitive.contains(name) {
            if let value = values[name] {
                literal[name] = value.expression
            } else if let match = declaration.firstMatch(of: /(?m)^\s*default\s*=\s*(.+?)\s*$/) {
                // Only single-line defaults inline; `[`, `{` or a heredoc
                // opening a multi-line value stays a variable.
                let value = String(match.1)
                let opensBlock = ["[", "{"].contains(value) || value.hasPrefix("<<")
                if !opensBlock { literal[name] = value }
            }
        }
        for (name, value) in values where literal[name] == nil && !sensitive.contains(name) { literal[name] = value.expression }
        guard !literal.isEmpty else { return }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "tf" && !file.lastPathComponent.hasSuffix("_import.tf")
            && !["variables.tf", "provider.tf"].contains(file.lastPathComponent) {
            let text = try String(contentsOf: file, encoding: .utf8)
            let updated = BlockCapture.replacing(in: text, pattern: #"\bvar\.([a-zA-Z0-9_]+)\b"#) { match in
                literal[match[1]]
            }
            if updated != text { try Data(updated.utf8).write(to: file) }
        }
    }

    /// A sensitive variable the configuration still references after
    /// `inlineVariables`: its declaration, without any default, and the
    /// value terraform.tfvars gave it (nil when the export has none).
    public struct SensitiveVariable: Sendable, Equatable {
        public var name: String
        public var declaration: String
        public var value: String?

        public init(name: String, declaration: String, value: String?) {
            self.name = name
            self.declaration = declaration
            self.value = value
        }
    }

    /// The sensitive variables the directory's resources reference. The
    /// declarations lose any `default`, so the value only ever comes from
    /// the Keychain at deploy time.
    public static func sensitiveVariables(directory: URL) -> [SensitiveVariable] {
        let declarations = BlockCapture.parseVariableDeclarations(at: directory.appending(path: "variables.tf"))
        let values = BlockCapture.parseTfvars(at: directory.appending(path: "terraform.tfvars"))
        var referenced: Set<String> = []
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "tf" && !file.lastPathComponent.hasSuffix("_import.tf")
            && !["variables.tf", "provider.tf"].contains(file.lastPathComponent) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for match in text.matches(of: /\bvar\.([a-zA-Z0-9_]+)\b/) { referenced.insert(String(match.1)) }
        }
        return declarations
            .filter { referenced.contains($0.key) && isSensitive($0.value) }
            .sorted { $0.key < $1.key }
            .map { name, declaration in
                // The files hold the value escaped; the engine takes an
                // environment value literally, so the Keychain gets the value itself.
                var value = values[name].map(HCLStringValue.quoted)
                if value == nil, let match = declaration.firstMatch(of: /(?m)^\s*default\s*=\s*"(.*)"\s*$/) {
                    value = HCLStringValue.quoted(String(match.1))
                }
                return SensitiveVariable(name: name, declaration: withoutDefault(declaration), value: value)
            }
    }

    static func isSensitive(_ declaration: String) -> Bool {
        declaration.range(of: #"(?m)^\s*sensitive\s*=\s*true\b"#, options: .regularExpression) != nil
    }

    /// The declaration without its single-line `default = …` line.
    static func withoutDefault(_ declaration: String) -> String {
        declaration.replacingOccurrences(of: #"(?m)^\s*default\s*=.*\n?"#, with: "", options: .regularExpression)
    }

    /// Variable names declared in a file, e.g. the adopted configuration's
    /// sensitive variables.
    public static func declaredVariableNames(in file: URL) -> [String] {
        BlockCapture.parseVariableDeclarations(at: file).keys.sorted()
    }

    /// Writes the sensitive variables' declarations into `file`, keeping the
    /// ones already there (a later Adopt adds to the same file).
    public static func mergeSensitiveDeclarations(_ variables: [SensitiveVariable], into file: URL) throws {
        var declarations = BlockCapture.parseVariableDeclarations(at: file)
        for variable in variables where declarations[variable.name] == nil {
            declarations[variable.name] = variable.declaration
        }
        guard !declarations.isEmpty else { return }
        let header = "# Sensitive values of the adopted configuration. Their values are never in\n# this repository: each is kept in the Keychain and passed in at deploy time.\n\n"
        let body = declarations.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n\n")
        try Data((header + body + "\n").utf8).write(to: file, options: .atomic)
    }

    /// Points `.id` references to objects that will not be adopted at the
    /// object's existing Jamf ID (from its import block), so adopted
    /// objects keep working when what they reference stays unmanaged. Run
    /// before `prune`, which removes those import blocks.
    public static func pinReferences(directory: URL, keeping kept: Set<String>) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var ids: [String: String] = [:]
        for file in files where file.lastPathComponent.hasSuffix("_import.tf") {
            let text = try String(contentsOf: file, encoding: .utf8)
            for block in topLevelBlocks(in: text) {
                guard let to = block.firstMatch(of: /\bto\s*=\s*([a-z0-9_]+\.[A-Za-z0-9_-]+)/),
                      let id = block.firstMatch(of: /\bid\s*=\s*"([^"]+)"/) else { continue }
                ids[String(to.1)] = String(id.1)
            }
        }
        let leftOut = ids.filter { !kept.contains($0.key) }
        guard !leftOut.isEmpty else { return }
        for file in files where file.pathExtension == "tf" && !file.lastPathComponent.hasSuffix("_import.tf") {
            let text = try String(contentsOf: file, encoding: .utf8)
            let updated = BlockCapture.replacing(in: text, pattern: #"\b((?:jamfplatform|jamfpro)_[a-z0-9_]+\.[A-Za-z0-9_-]+)\.id\b"#) { match in
                leftOut[match[1]].map { "\"\($0)\"" }
            }
            if updated != text { try Data(updated.utf8).write(to: file) }
        }
    }

    /// The objects to adopt for a selection: `kept` plus every object a kept
    /// object references by an attribute other than `.id` (a Jamf Pro ID or
    /// a name) — only `.id` can be pinned from import blocks, so those must
    /// be managed too. Objects already managed are referenced as they are.
    /// A selected object that needs one of `unavailable` (unmanageable, or
    /// managed by a block) cannot be adopted and is returned as left out.
    public static func adoptableSelection(
        directory: URL, kept: Set<String>, alreadyManaged: Set<String> = [], unavailable: Set<String> = []
    ) -> (kept: Set<String>, leftOut: Set<String>) {
        var blocks: [String: String] = [:]
        let files = (try? configurationFiles(in: directory, includeImports: false)) ?? []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for block in topLevelBlocks(in: text) {
                guard let header = block.firstMatch(of: /^resource\s+"([a-z0-9_]+)"\s+"([A-Za-z0-9_-]+)"/) else { continue }
                blocks["\(header.1).\(header.2)"] = block
            }
        }
        func requiredReferences(of address: String) -> Set<String> {
            guard let block = blocks[address] else { return [] }
            return Set(block.matches(of: /\b((?:jamfplatform|jamfpro)_[a-z0-9_]+\.[A-Za-z0-9_-]+)\.([a-z_]+)\b/)
                .filter { $0.2 != "id" }
                .map { String($0.1) }
                .filter { blocks[$0] != nil && !alreadyManaged.contains($0) })
        }
        // Everything a selected object needs, following required references
        // through objects that will be adopted with it.
        func needs(of selected: String) -> (objects: Set<String>, blocked: Bool) {
            var seen: Set<String> = [selected]
            var stack = [selected]
            while let address = stack.popLast() {
                for referenced in requiredReferences(of: address) {
                    if unavailable.contains(referenced) { return ([], true) }
                    if seen.insert(referenced).inserted { stack.append(referenced) }
                }
            }
            return (seen, false)
        }
        var result: Set<String> = []
        var leftOut: Set<String> = []
        for selected in kept {
            let (objects, blocked) = needs(of: selected)
            if blocked { leftOut.insert(selected) } else { result.formUnion(objects) }
        }
        return (result, leftOut)
    }

    /// Rewrites the export so only `keptAddresses` remain; matching import
    /// blocks follow their resources automatically.
    public static func prune(directory: URL, keeping keptAddresses: Set<String>) throws {
        // Every file splits cleanly before any is rewritten.
        var pruned: [(file: URL, kept: [String])] = []
        for file in try configurationFiles(in: directory, includeImports: true) {
            let text = try String(contentsOf: file, encoding: .utf8)
            var kept: [String] = []
            for block in try checkedTopLevelBlocks(in: text) {
                guard let header = block.split(separator: "\n").first else { continue }
                if let match = header.firstMatch(of: /^resource\s+"([a-z0-9_]+)"\s+"([A-Za-z0-9_-]+)"/) {
                    if keptAddresses.contains("\(match.1).\(match.2)") { kept.append(block) }
                } else if header.starts(with: /import\s/) {
                    // Keep the import only when its target resource stays.
                    if let target = block.firstMatch(of: /to\s*=\s*([a-z0-9_]+\.[A-Za-z0-9_-]+)/),
                       keptAddresses.contains(String(target.1)) {
                        kept.append(block)
                    }
                } else {
                    kept.append(block)
                }
            }
            pruned.append((file, kept))
        }
        for (file, kept) in pruned {
            if kept.isEmpty {
                try FileManager.default.removeItem(at: file)
            } else {
                try Data((kept.joined(separator: "\n\n") + "\n").utf8).write(to: file)
            }
        }
        try removeUnusedSupportFiles(directory: directory)
    }

    /// Removes support files no remaining configuration loads: the scripts
    /// and profiles of objects left out must not travel with the rest (they
    /// can hold secrets, and adopted files are saved in the store).
    static func removeUnusedSupportFiles(directory: URL) throws {
        let fileManager = FileManager.default
        let supportURL = directory.appending(path: "support_files")
        guard fileManager.fileExists(atPath: supportURL.path) else { return }
        // Every .tf file counts, variables.tf too: a variable default can
        // point at a support file.
        let configuration = ((try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "tf" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
        let base = supportURL.resolvingSymlinksInPath().path
        var unused: [URL] = []
        let enumerator = fileManager.enumerator(at: supportURL, includingPropertiesForKeys: [.isRegularFileKey])
        while let item = enumerator?.nextObject() as? URL {
            guard (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let resolved = item.resolvingSymlinksInPath().path
            guard resolved.hasPrefix(base + "/") else { continue }
            let relative = String(resolved.dropFirst(base.count + 1))
            if !configuration.contains("support_files/\(relative)") { unused.append(item) }
        }
        for item in unused { try fileManager.removeItem(at: item) }
    }

    /// jamformer emits Terraform-style identity imports
    /// (`identity = { id = "13" }`); the provider's identity-import path
    /// returns no state under OpenTofu, so they are rewritten to the
    /// documented string-ID form (`id = "13"`).
    public static func normalizeImportBlocks(directory: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix("_import.tf") }
        for file in files {
            var text = try String(contentsOf: file, encoding: .utf8)
            text = text.replacingOccurrences(
                of: #"identity\s*=\s*\{\s*id\s*=\s*"([^"]+)"\s*\}"#,
                with: "id = \"$1\"",
                options: .regularExpression
            )
            // The workspace defines the provider itself.
            for name in ["jamfplatform", "jamfpro"] {
                text = text.replacingOccurrences(of: "  provider = \(name)\n\n", with: "")
                text = text.replacingOccurrences(of: "  provider = \(name)\n", with: "")
            }
            try Data(text.utf8).write(to: file)
        }
    }

    /// PreStage sections the exporter can leave out (device naming,
    /// purchasing, location, account settings, Setup Assistant skips) would
    /// be cleared by the first deploy after adoption. They are ignored
    /// instead, so the values in Jamf stay as they are.
    static let omittablePreStageSections: [String: [String]] = [
        "jamfplatform_pro_computer_prestage_enrollment": ["account_settings", "location_information", "purchasing_information", "skip_setup_items"],
        "jamfplatform_pro_mobile_device_prestage_enrollment": ["location_information", "names", "purchasing_information", "skip_setup_items"],
        "jamfpro_computer_prestage_enrollment": ["account_settings", "location_information", "purchasing_information", "skip_setup_items"],
        "jamfpro_mobile_device_prestage_enrollment": ["location_information", "names", "purchasing_information", "skip_setup_items"],
    ]

    public static func protectOmittedSections(directory: URL) throws {
        for file in try configurationFiles(in: directory) {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard omittablePreStageSections.keys.contains(where: { text.contains("resource \"\($0)\"") }) else { continue }
            let blocks = try checkedTopLevelBlocks(in: text).map { block -> String in
                guard let header = block.firstMatch(of: /^resource\s+"([a-z0-9_]+)"/),
                      let sections = omittablePreStageSections[String(header.1)],
                      !block.contains("\n  lifecycle {")
                else { return block }
                let missing = sections.filter {
                    block.range(of: "\\n  \($0)\\s+=", options: .regularExpression) == nil
                }
                guard !missing.isEmpty, let close = block.range(of: "}", options: .backwards) else { return block }
                return block[..<close.lowerBound]
                    + "\n  lifecycle {\n    ignore_changes = [\(missing.joined(separator: ", "))]\n  }\n}"
            }
            try Data((blocks.joined(separator: "\n\n") + "\n").utf8).write(to: file)
        }
    }

    // MARK: Scanning helpers

    static func configurationFiles(in directory: URL, includeImports: Bool = false) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "tf" }
            .filter { !["provider.tf", "variables.tf", "versions.tf"].contains($0.lastPathComponent) }
            .filter { includeImports || !$0.lastPathComponent.hasSuffix("_import.tf") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func resourceBlocks(in text: String) -> [String] {
        topLevelBlocks(in: text).filter { $0.hasPrefix("resource") }
    }

    /// Configuration the block splitter could not follow: rewriting it would
    /// lose lines, so the caller stops instead.
    public enum SplitError: LocalizedError, Equatable {
        /// A non-empty line outside every block (line number, 1-based).
        case strayLine(Int)
        /// A block, string or heredoc still open at the end of the file.
        case unterminated(Int)

        public var errorDescription: String? {
            switch self {
            case .strayLine(let line):
                "The exported configuration has a line outside every block (line \(line)) that couldn’t be read. Nothing was changed; export again, or leave that object out."
            case .unterminated(let line):
                "The exported configuration has a block that never closes (from line \(line)). Nothing was changed; export again, or leave that object out."
            }
        }
    }

    /// Splits a file into top-level `xxx { … }` blocks. Braces inside quoted
    /// strings, template interpolations, heredocs and comments don't count.
    /// Lines it can't place are left out; use `checkedTopLevelBlocks` where
    /// the result is written back as configuration.
    public static func topLevelBlocks(in text: String) -> [String] {
        splitBlocks(in: text).blocks
    }

    /// `topLevelBlocks`, throwing instead of leaving out a non-empty line
    /// (comments aside) or an unterminated block.
    public static func checkedTopLevelBlocks(in text: String) throws -> [String] {
        let split = splitBlocks(in: text)
        if let error = split.error { throw error }
        return split.blocks
    }

    static func splitBlocks(in text: String) -> (blocks: [String], error: SplitError?) {
        var blocks: [String] = []
        var current: [Substring] = []
        var scanner = HCLScanner()
        var inBlock = false
        var blockStart = 0
        var error: SplitError?

        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if !inBlock {
                guard line.first?.isLetter == true else {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("//"), error == nil {
                        error = .strayLine(index + 1)
                    }
                    continue
                }
                inBlock = true
                blockStart = index + 1
                current = [line]
                scanner = HCLScanner()
                scanner.scan(line)
                if scanner.isAtTopLevel && line.contains("{") {
                    blocks.append(current.joined(separator: "\n"))
                    inBlock = false
                }
                continue
            }
            current.append(line)
            scanner.scan(line)
            if scanner.sawUnterminatedString, error == nil { error = .unterminated(blockStart) }
            if scanner.isAtTopLevel {
                blocks.append(current.joined(separator: "\n"))
                current = []
                inBlock = false
            }
        }
        if inBlock && !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
            if error == nil { error = .unterminated(blockStart) }
        }
        return (blocks, error)
    }

    /// The object's own name: an attribute of the resource itself first (a
    /// Blueprint's steps have names of their own, and come before its `name`
    /// in an export), then a nested one (a profile's `general.name`).
    static func displayName(in block: String) -> String? {
        let topLevel = topLevelLines(in: block)
        let all = block.split(separator: "\n")
        for (key, lines) in [("display_name", topLevel), ("name", topLevel), ("title", topLevel),
                             ("display_name", all), ("name", all), ("title", all)] {
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix(key) else { continue }
                let rest = trimmed.dropFirst(key.count)
                guard let first = rest.first, first == " " || first == "=" else { continue }
                guard let range = rest.range(of: #"=\s*"([^"]*)""#, options: .regularExpression) else { continue }
                let value = rest[range].drop { $0 != "\"" }.dropFirst().dropLast()
                return String(value)
            }
        }
        return nil
    }

    /// The lines of a resource block that sit directly inside it, outside
    /// any nested `{ }`, `[ ]` or `( )` (brackets inside strings and
    /// heredocs, such as a script's contents, don't count).
    static func topLevelLines(in block: String) -> [Substring] {
        var depth = 0
        var result: [Substring] = []
        var heredocEnd: String?
        for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
            if let end = heredocEnd {
                if line.trimmingCharacters(in: .whitespaces) == end { heredocEnd = nil }
                continue
            }
            if depth == 1 { result.append(line) }
            if let opener = line.firstMatch(of: /<<-?([A-Za-z_][A-Za-z0-9_]*)\s*$/) {
                heredocEnd = String(opener.1)
            }
            var inString = false
            var escaped = false
            for character in line {
                if inString {
                    if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                    continue
                }
                switch character {
                case "\"": inString = true
                case "{", "[", "(": depth += 1
                case "}", "]", ")": depth -= 1
                default: break
                }
            }
        }
        return result
    }
}
