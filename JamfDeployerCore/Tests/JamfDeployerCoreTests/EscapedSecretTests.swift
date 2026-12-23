import Foundation
import Testing
@testable import JamfDeployerCore

/// Secrets Adopt keeps in the Keychain are the values themselves, not their
/// HCL-escaped text: the engine takes `TF_VAR_…` literally. Fake values only.
@Suite("Adopt: escaped secret values")
struct EscapedSecretTests {
    @Test("HCL escapes are undone", arguments: [
        (#"P@ss\\word1"#, #"P@ss\word1"#),
        (#"a\"b"#, #"a"b"#),
        (#"tab\there"#, "tab\there"),
        (#"line\nnext\r"#, "line\nnext\r"),
        (#"$${HOME} and %%{if}"#, #"${HOME} and %{if}"#),
        (#"é\U0001F511"#, "é🔑"),
        (#"unknown \q stays"#, #"unknown \q stays"#),
        (#"trailing \"#, #"trailing \"#),
    ])
    func unescapes(escaped: String, value: String) {
        #expect(HCLStringValue.quoted(escaped) == value)
    }

    @Test("Sensitive values from terraform.tfvars reach the Keychain unescaped, heredocs too")
    func tfvarsValuesAreUnescaped() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "escaped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["fake_backslash", "fake_template", "fake_quote", "fake_heredoc"]
        try Data(names.map { "variable \"\($0)\" {\n  type      = string\n  sensitive = true\n}\n" }.joined(separator: "\n").utf8)
            .write(to: folder.appending(path: "variables.tf"))
        try Data(#"""
        fake_backslash = "FAKE\\pass"
        fake_template = "FAKE$${x}%%{y}"
        fake_quote = "FAKE\"q\tt"
        fake_heredoc = <<EOT
        FAKE line one \ "two"
        $${kept}
        EOT
        """#.utf8).write(to: folder.appending(path: "terraform.tfvars"))
        try Data(("resource \"jamfplatform_pro_script\" \"fake\" {\n"
            + names.map { "  \($0) = var.\($0)\n" }.joined() + "}\n").utf8)
            .write(to: folder.appending(path: "fake.tf"))

        let values = Dictionary(uniqueKeysWithValues: ExportedObjectInventory.sensitiveVariables(directory: folder)
            .map { ($0.name, $0.value) })
        #expect(values["fake_backslash"] == #"FAKE\pass"#)
        #expect(values["fake_template"] == "FAKE${x}%{y}")
        #expect(values["fake_quote"] == "FAKE\"q\tt")
        #expect(values["fake_heredoc"] == "FAKE line one \\ \"two\"\n${kept}\n")
    }

    @Test("A located secret with an escaped quote is taken whole and kept unescaped")
    func escapedQuoteInsideTheValue() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "escaped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"""
        resource "jamfplatform_pro_script" "fake" {
          name     = "Fake"
          password = "FAKEabcdef\"gh\\ij"
        }

        """#.utf8).write(to: folder.appending(path: "pro_script.tf"))
        let located = AdoptSecrets.locate(in: folder, jamformerFindings: [],
                                          selected: ["jamfplatform_pro_script.fake"], notSecret: [])
        let found = try #require(located.values.first)
        #expect(found.value == #"FAKEabcdef\"gh\\ij"#)

        let replaced = try AdoptSecrets.replace(in: folder, values: located.values, taken: [])
        #expect(replaced.notReplaced.isEmpty)
        #expect(replaced.variables.first?.value == #"FAKEabcdef"gh\ij"#)
        let text = try String(contentsOf: folder.appending(path: "pro_script.tf"), encoding: .utf8)
        #expect(!text.contains("FAKE"))
        #expect(text.contains("password = var.secret_"))
    }
}
