import Foundation

/// Exported content jamfplatform 1.12.0 and later refuse at plan time, for
/// configurations that could never work in Jamf. Capture, clone and adopt
/// deal with it before anything reaches a Preview:
///
/// - A Blueprint without steps is left out: `component_blocks` takes 1 to 100
///   blocks (an empty Blueprint made in Jamf exports none).
/// - A signed (or otherwise non-plist) configuration profile is left out:
///   only an unsigned plist document deploys. jamformer leaves such a payload
///   inline instead of writing it to a `.mobileconfig` file.
/// - A policy's Disable FileVault account action is left out: Jamf Pro keeps
///   it only when it's set in Jamf Pro itself, and drops it from every policy
///   written through the API.
/// - An empty `popup_menu_choices` on an extension attribute that isn't a
///   pop-up menu is dropped: it means nothing there, and is refused.
///
/// Each object or action left out gets a note; the dropped empty list doesn't
/// change anything in Jamf, so it gets none.
public nonisolated enum PluginRefusals {
    static let blueprintType = "jamfplatform_blueprints_blueprint"
    static let profileTypes = [
        "jamfplatform_pro_macos_configuration_profile": "configuration profile",
        "jamfplatform_pro_mobile_device_configuration_profile": "mobile device configuration profile",
    ]
    static let policyType = "jamfplatform_pro_policy"
    static let extensionAttributeTypes: Set<String> = [
        "jamfplatform_pro_computer_extension_attribute",
        "jamfplatform_pro_mobile_device_extension_attribute",
        "jamfplatform_pro_user_extension_attribute",
    ]

    /// The note for an object left out whole, or nil when it deploys.
    public static func leftOutNote(forBlock block: String) -> String? {
        guard let header = block.firstMatch(of: /^resource\s+"([a-z0-9_]+)"/) else { return nil }
        let type = String(header.1)
        if type == blueprintType, !hasSteps(block) {
            return "Left out the Blueprint “\(objectName(in: block))”: it has no steps, and a Blueprint needs at least one to deploy. Add a step in Jamf and export again to include it."
        }
        if let kind = profileTypes[type], isSignedProfile(block) {
            return "Left out the \(kind) “\(objectName(in: block))”: it is signed, and only unsigned profiles deploy. Upload an unsigned copy in Jamf Pro and export again to include it."
        }
        return nil
    }

    /// The text with the objects that can't deploy left out, the settings
    /// the plugin refuses removed, a note for each, and the addresses of the
    /// objects left out (their import blocks and references must go too).
    public static func cleaned(_ text: String) -> (text: String, notes: [String], leftOut: Set<String>) {
        guard text.contains("resource \"\(blueprintType)\"") || text.contains("resource \"\(policyType)\"")
            || profileTypes.keys.contains(where: { text.contains("resource \"\($0)\"") })
            || extensionAttributeTypes.contains(where: { text.contains("resource \"\($0)\"") })
        else { return (text, [], []) }
        var notes: [String] = []
        var leftOut: Set<String> = []
        var changed = false
        var kept: [String] = []
        for block in ExportedObjectInventory.topLevelBlocks(in: text) {
            if let note = leftOutNote(forBlock: block) {
                notes.append(note)
                if let address = address(of: block) { leftOut.insert(address) }
                changed = true
                continue
            }
            let settings = cleanedSettings(block)
            notes += settings.notes
            if settings.block != block { changed = true }
            kept.append(settings.block)
        }
        guard changed else { return (text, notes, leftOut) }
        return (kept.isEmpty ? "" : kept.joined(separator: "\n\n") + "\n", notes, leftOut)
    }

    /// Adopt: the addresses of the exported objects that can't deploy, with
    /// the note for each; they are left out before staging.
    public static func objectsLeftOut(in directory: URL) -> [String: String] {
        var result: [String: String] = [:]
        for file in (try? ExportedObjectInventory.configurationFiles(in: directory)) ?? [] {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for block in ExportedObjectInventory.topLevelBlocks(in: text) {
                if let note = leftOutNote(forBlock: block), let address = address(of: block) {
                    result[address] = note
                }
            }
        }
        return result
    }

    /// Adopt: the refused settings of the staged objects removed, with a
    /// note for each that changes what Jamf keeps.
    public static func cleanSettings(directory: URL) throws -> [String] {
        var notes: [String] = []
        for file in try ExportedObjectInventory.configurationFiles(in: directory) {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("resource \"\(policyType)\"")
                || extensionAttributeTypes.contains(where: { text.contains("resource \"\($0)\"") }) else { continue }
            var changed = false
            let blocks = ExportedObjectInventory.topLevelBlocks(in: text).map { block -> String in
                let settings = cleanedSettings(block)
                notes += settings.notes
                if settings.block != block { changed = true }
                return settings.block
            }
            if changed {
                try Data((blocks.joined(separator: "\n\n") + "\n").utf8).write(to: file)
            }
        }
        return notes
    }

    // MARK: Objects

    /// A Blueprint holds steps when its `component_blocks` list has an object in it.
    static func hasSteps(_ block: String) -> Bool {
        block.range(of: #"\n  component_blocks\s*=\s*\[\s*\{"#, options: .regularExpression) != nil
    }

    /// A profile whose payload jamformer kept inline (it writes every plist
    /// payload to a `.mobileconfig` file) and that isn't XML: a signed
    /// profile, PEM or base64 CMS, or anything else that isn't a plist.
    static func isSignedProfile(_ block: String) -> Bool {
        if let quoted = block.firstMatch(of: /\n\s*payloads\s*=\s*"((?:[^"\\]|\\.)*)"/) {
            let value = HCLStringValue.quoted(String(quoted.1)).trimmingCharacters(in: .whitespacesAndNewlines)
            return !value.isEmpty && !value.hasPrefix("<")
        }
        if let heredoc = block.firstMatch(of: /\n\s*payloads\s*=\s*<<-?([A-Za-z_]+)\n([^\n]*)/) {
            let first = String(heredoc.2).trimmingCharacters(in: .whitespaces)
            return !first.isEmpty && !first.hasPrefix("<") && first != String(heredoc.1)
        }
        return false
    }

    // MARK: Settings

    static func cleanedSettings(_ block: String) -> (block: String, notes: [String]) {
        guard let header = block.firstMatch(of: /^resource\s+"([a-z0-9_]+)"/) else { return (block, []) }
        let type = String(header.1)
        if type == policyType, block.contains("DisableFileVault") {
            let result = removingDisableFileVault(from: block)
            guard result.removed > 0 else { return (block, []) }
            return (result.block, ["Left out the Disable FileVault account action of the policy “\(objectName(in: block))”: Jamf Pro keeps it only when it’s set in Jamf Pro itself. Set it there again if the policy needs it."])
        }
        if extensionAttributeTypes.contains(type),
           block.range(of: #"\n  popup_menu_choices\s*=\s*\[\s*\]"#, options: .regularExpression) != nil,
           block.range(of: #"\n  input_type\s*=\s*"(POPUP|Pop-up Menu)""#, options: .regularExpression) == nil {
            return (BlockCapture.removingAttribute("popup_menu_choices", from: block), [])
        }
        return (block, [])
    }

    /// The policy with every `local_accounts` entry whose action is
    /// `DisableFileVault` removed; without any entry left, the attribute
    /// goes (an omitted list leaves what Jamf has).
    static func removingDisableFileVault(from block: String) -> (block: String, removed: Int) {
        guard let start = block.range(of: #"\n  local_accounts\s*=\s*\["#, options: .regularExpression) else { return (block, 0) }
        let listOpen = block.index(before: start.upperBound)
        guard let list = listElements(in: block, openingBracket: listOpen) else { return (block, 0) }
        let kept = list.elements.filter { element in
            block[element].range(of: #"\baction\s*=\s*"DisableFileVault""#, options: .regularExpression) == nil
        }
        let removed = list.elements.count - kept.count
        guard removed > 0 else { return (block, 0) }
        if kept.isEmpty {
            return (BlockCapture.removingAttribute("local_accounts", from: block), removed)
        }
        let rebuilt = "[" + kept.map { String(block[$0]) }.joined(separator: ", ") + "]"
        var result = block
        result.replaceSubrange(listOpen...list.closingBracket, with: rebuilt)
        return (result, removed)
    }

    /// The `{ … }` elements of the list whose `[` is at `openingBracket`, and
    /// its closing `]`; nil when the list doesn't close or holds anything else.
    static func listElements(in text: String, openingBracket: String.Index)
        -> (elements: [Range<String.Index>], closingBracket: String.Index)? {
        var elements: [Range<String.Index>] = []
        var depth = 0
        var elementStart: String.Index?
        var inString = false
        var index = text.index(after: openingBracket)
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if character == "\\" {
                    index = text.index(after: index)
                    if index < text.endIndex { index = text.index(after: index) }
                    continue
                }
                if character == "\"" { inString = false }
            } else {
                switch character {
                case "\"":
                    inString = true
                case "{", "[", "(":
                    if depth == 0 {
                        guard character == "{" else { return nil }
                        elementStart = index
                    }
                    depth += 1
                case "}", "]", ")":
                    if depth == 0 {
                        guard character == "]" else { return nil }
                        return (elements, index)
                    }
                    depth -= 1
                    if depth == 0, let start = elementStart {
                        elements.append(start..<text.index(after: index))
                        elementStart = nil
                    }
                default:
                    if depth == 0, !character.isWhitespace, character != "," { return nil }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    // MARK: Helpers

    static func address(of block: String) -> String? {
        block.firstMatch(of: /^resource\s+"([a-z0-9_]+)"\s+"([A-Za-z0-9_-]+)"/).map { "\($0.1).\($0.2)" }
    }

    /// The object's own `name` first (a Blueprint's steps have names too,
    /// and come first in an export), then a nested one (a profile's
    /// `general.name`).
    static func objectName(in block: String) -> String {
        for line in ExportedObjectInventory.topLevelLines(in: block) {
            if let match = line.firstMatch(of: /^\s*name\s*=\s*"((?:[^"\\]|\\.)*)"/) {
                return HCLStringValue.quoted(String(match.1))
            }
        }
        return block.firstMatch(of: /\n\s+name\s*=\s*"((?:[^"\\]|\\.)*)"/).map { HCLStringValue.quoted(String($0.1)) } ?? "unnamed"
    }
}
