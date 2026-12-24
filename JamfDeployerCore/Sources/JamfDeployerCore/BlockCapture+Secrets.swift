import Foundation

nonisolated extension BlockCapture {
    /// What a capture does with the possible secrets in its objects.
    struct SecretPlan {
        /// The configuration texts with every value replaced by its variable.
        var fileTexts: [(name: String, text: String)]
        var settings: [CapturedSecret]
        /// Support files (path inside `files/`) that became templates, with
        /// their templated text.
        var templatedSupportFiles: [String: String]
        /// Findings that couldn't become a secret setting: the object is
        /// captured as it is, with this warning (as before 1.1.0).
        var warnings: [String] = []
    }

    /// Finds the values behind jamformer's findings and the app's own scan,
    /// keeps the ones in captured objects, and replaces each with a secret
    /// setting: `.tf` values become `var.<key>`, support files become
    /// `templatefile()` templates. A finding in a captured object whose
    /// value can't be found or replaced keeps the object as it is, with a
    /// warning to review it.
    static func planSecretSettings(
        request: Request,
        fileTexts: [(name: String, text: String)],
        localAddresses: Set<String>
    ) throws -> SecretPlan {
        let reportDirectory = request.resolutionDirectory ?? request.sourceDirectory
        func fallbackObject(_ finding: SecretFinding) -> SecretObjectFinding {
            SecretObjectFinding(address: nil, objectType: "File", objectName: finding.path, rule: finding.rule)
        }

        var found: [(value: String, object: SecretObjectFinding)] = []
        var warnings: [String] = []
        for finding in request.secretFindings {
            let object = SecretScan.objectFindings([finding.location], in: reportDirectory).first
                ?? fallbackObject(finding.location)
            // Only objects in this capture count; a file no object uses is
            // never captured.
            let captured = object.address.map(localAddresses.contains) ?? false
            guard let value = SecretScan.value(of: finding, in: reportDirectory) else {
                if captured { warnings.append(notTemplatedWarning(object.objectDescription, rule: object.rule)) }
                continue
            }
            found.append((value, object))
        }
        for match in SecretScan.exportMatches(request.sourceDirectory) {
            let object = SecretScan.objectFindings([match.finding], in: request.sourceDirectory).first
                ?? fallbackObject(match.finding)
            found.append((match.value, object))
        }

        // Support files, by their path inside support_files/.
        var supportTexts: [String: String] = [:]
        let supportURL = request.sourceDirectory.appending(path: "support_files")
        let base = supportURL.resolvingSymlinksInPath().path
        let enumerator = FileManager.default.enumerator(at: supportURL, includingPropertiesForKeys: [.isRegularFileKey])
        while let item = enumerator?.nextObject() as? URL {
            guard (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let data = try? Data(contentsOf: item), let text = SecretScan.scannableText(data) else { continue }
            let resolved = item.resolvingSymlinksInPath().path
            guard resolved.hasPrefix(base + "/") else { continue }
            supportTexts[String(resolved.dropFirst(base.count + 1))] = text
        }

        let joined = fileTexts.map(\.text).joined(separator: "\n")
        var settings: [CapturedSecret] = []
        var usedKeys: Set<String> = []
        var hclReplacements: [(value: String, key: String)] = []
        var supportReplacements: [String: [(value: String, key: String)]] = [:]
        var supportObjects: [String: String] = [:]
        var seenValues: Set<String> = []
        let ordered = found.sorted {
            ($0.object.objectName, $0.object.rule, $0.value) < ($1.object.objectName, $1.object.rule, $1.value)
        }
        for entry in ordered where seenValues.insert(entry.value).inserted {
            let inConfiguration = joined.contains(entry.value)
            let files = supportTexts
                .filter { $0.value.contains(entry.value) && joined.contains("files/\($0.key)") }
                .map(\.key).sorted()
            guard inConfiguration || !files.isEmpty else { continue }
            let key = uniqueSecretKey(for: entry.object.objectName, taken: &usedKeys)
            settings.append(CapturedSecret(
                key: key, title: "Secret in \(midSentence(entry.object))",
                objectDescription: entry.object.objectDescription, rule: entry.object.rule))
            if inConfiguration { hclReplacements.append((entry.value, key)) }
            for file in files {
                supportReplacements[file, default: []].append((entry.value, key))
                supportObjects[file] = supportObjects[file] ?? entry.object.objectDescription
            }
        }

        var texts = fileTexts.map { ($0.name, SecretScan.referencing($0.text, replacing: hclReplacements)) }
        var templated: [String: String] = [:]
        for (file, replacements) in supportReplacements.sorted(by: { $0.key < $1.key }) {
            let call = "file(\"${path.module}/files/\(file)\")"
            guard texts.contains(where: { $0.1.contains(call) }), let text = supportTexts[file] else {
                warnings.append(notTemplatedWarning(supportObjects[file] ?? file, rule: nil))
                continue
            }
            let variables = replacements.map { "\($0.key) = var.\($0.key)" }.joined(separator: ", ")
            let template = "templatefile(\"${path.module}/files/\(file)\", { \(variables) })"
            texts = texts.map { ($0.0, $0.1.replacingOccurrences(of: call, with: template)) }
            templated[file] = SecretScan.templated(text, replacing: replacements)
        }
        return SecretPlan(
            fileTexts: texts.map { (name: $0.0, text: $0.1) },
            settings: settings, templatedSupportFiles: templated, warnings: warnings)
    }

    /// The warning for a possible secret left in place.
    static func notTemplatedWarning(_ object: String, rule: String?) -> String {
        "\(object) keeps a value that looks like a secret\(rule.map { " (\($0))" } ?? ""): it couldn’t be turned into a secret setting. Review the block before sharing or deploying it, or remove the secret in Jamf and export again."
    }

    /// `secret_<object name>`, lower case, unique within the block.
    static func uniqueSecretKey(for objectName: String, taken: inout Set<String>) -> String {
        var stem = objectName.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if stem.count > 40 { stem = String(stem.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "_")) }
        let base = "secret_" + (stem.isEmpty ? "value" : stem)
        var key = base
        var counter = 2
        while taken.contains(key) {
            key = "\(base)_\(counter)"
            counter += 1
        }
        taken.insert(key)
        return key
    }

    /// "script “Bind to AD”" for use inside a sentence.
    static func midSentence(_ object: SecretObjectFinding) -> String {
        guard object.address != nil else { return object.objectName }
        let type = object.objectType.hasPrefix("macOS") || object.objectType.hasPrefix("iOS")
            ? object.objectType
            : object.objectType.prefix(1).lowercased() + object.objectType.dropFirst()
        return "\(type) “\(object.objectName)”"
    }
}

// MARK: Values Jamf hides in Blueprints

nonisolated extension BlockCapture {
    /// The rule a hidden Blueprint value's secret setting names.
    static let maskedValueRule = "Hidden by Jamf"

    /// A value Jamf returns hidden: four or more asterisks and nothing else
    /// (Jamf's own mask is ten), as JTKit's `JamfPlatform.MaskedValues` reads it.
    static func isMask(_ value: String) -> Bool {
        value.count >= 4 && value.allSatisfy { $0 == "*" }
    }

    /// Blueprints return some values hidden (a Wi-Fi payload's `Password`,
    /// the credentials of its EAP configuration), so a captured or cloned
    /// Blueprint holds the asterisks instead. Jamf refuses them in a new
    /// Blueprint, and jamfplatform 1.12.0 and later refuse them at plan time,
    /// so each one becomes a secret setting of its own: Preview stops until
    /// the real value is entered for the tenant. A mask inside a JSON string
    /// (not a `jsonencode` value) can't be replaced and gets a warning.
    static func planMaskedValueSettings(
        fileTexts: [(name: String, text: String)],
        taken: Set<String>,
        namePrefixVariable: String = "${var.name_prefix}"
    ) -> (fileTexts: [(name: String, text: String)], settings: [CapturedSecret], warnings: [String]) {
        var usedKeys = taken
        var settings: [CapturedSecret] = []
        var warnings: [String] = []
        let texts = fileTexts.map { entry -> (name: String, text: String) in
            guard entry.text.contains("resource \"\(PluginRefusals.blueprintType)\""), entry.text.contains("****") else { return entry }
            let blocks = ExportedObjectInventory.topLevelBlocks(in: entry.text)
            var changed = false
            let rebuilt = blocks.map { block -> String in
                guard block.hasPrefix("resource \"\(PluginRefusals.blueprintType)\""), block.contains("****") else { return block }
                let name = PluginRefusals.objectName(in: block).replacingOccurrences(of: namePrefixVariable, with: "")
                var result = ""
                var rest = Substring(block)
                // `Key = "**********"` or `"Key" = "**********"`, in jsonencode() or a map.
                while let match = rest.firstMatch(of: /(?:"([^"\\\n]+)"|([A-Za-z0-9_.\-]+))(\s*[=:]\s*)"(\*{4,})"/) {
                    let settingKey = String(match.1 ?? match.2 ?? "value")
                    let key = uniqueSecretKey(for: "\(name) \(settingKey)", taken: &usedKeys)
                    settings.append(CapturedSecret(
                        key: key, title: "“\(settingKey)” in Blueprint “\(name)”",
                        objectDescription: "Blueprint “\(name)”", rule: maskedValueRule))
                    let keyText = match.output.0.dropLast(match.4.count + 2)
                    result += rest[..<match.range.lowerBound] + keyText + "var.\(key)"
                    rest = rest[match.range.upperBound...]
                    changed = true
                }
                result += rest
                if result.range(of: #"\\"\*{4,}\\""#, options: .regularExpression) != nil {
                    warnings.append("Blueprint “\(name)” keeps a value Jamf hides (asterisks) that couldn’t be turned into a secret setting. Replace the asterisks with the real value in the block before deploying it.")
                }
                return result
            }
            return changed ? (entry.name, rebuilt.joined(separator: "\n\n") + "\n") : entry
        }
        return (texts, settings, warnings)
    }
}
