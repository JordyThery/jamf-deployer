import Foundation
import Testing
@testable import JamfDeployerCore

// What jamfplatform 1.12.0 and later refuse at plan time, as an export
// writes it (Terraform's generated configuration: lists of objects as
// `[{ … }, { … }]`; jamformer moves every plist payload to a file and leaves
// a signed one inline).
@Suite("Content jamfplatform 1.12.0 refuses")
struct PluginRefusalsTests {
    static let emptyBlueprint = """
        resource "jamfplatform_blueprints_blueprint" "empty" {
          name             = "Empty draft"
          deployed         = false
          component_blocks = []
        }
        """

    static let blueprint = """
        resource "jamfplatform_blueprints_blueprint" "wifi" {
          name     = "Office Wi-Fi"
          deployed = true
          component_blocks = [{
            name = "Wi-Fi"
            legacy_payloads = [{
              payload_type = "com.apple.wifi.managed"
              settings = jsonencode({
                AutoJoin       = true
                EncryptionType = "WPA2"
                Password       = "**********"
                SSID_STR       = "Office"
              })
            }, {
              payload_type = "com.apple.wifi.managed"
              settings = jsonencode({
                EAPClientConfiguration = {
                  "UserName"     = "**********"
                  UserPassword = "**********"
                }
                SSID_STR = "Office-EAP"
              })
            }]
          }]
        }
        """

    static let signedProfile = """
        resource "jamfplatform_pro_macos_configuration_profile" "signed" {
          general = {
            name     = "Signed Restrictions"
            payloads = "MIAGCSqGSIb3DQEHAqCAMIACAQExDzANBglghkgBZQMEAgEFADCABgkqhkiG9w0BBwGggCSABIIE"
          }
        }
        """

    static let fileProfile = """
        resource "jamfplatform_pro_macos_configuration_profile" "plain" {
          general = {
            name     = "Plain Restrictions"
            payloads = file("${path.module}/support_files/macos_configuration_profiles/plain.mobileconfig")
          }
        }
        """

    static func policy(_ accounts: String) -> String {
        """
        resource "jamfplatform_pro_policy" "accounts" {
          name    = "Account Maintenance"
          enabled = true
          local_accounts = \(accounts)
          frequency = "Once per computer"
        }
        """
    }

    @Test("A Blueprint without steps is left out with a note; one with steps stays")
    func emptyBlueprintIsLeftOut() {
        let result = PluginRefusals.cleaned(Self.emptyBlueprint + "\n\n" + Self.blueprint)
        #expect(result.leftOut == ["jamfplatform_blueprints_blueprint.empty"])
        #expect(!result.text.contains("Empty draft"))
        #expect(result.text.contains("Office Wi-Fi"))
        #expect(result.notes == ["Left out the Blueprint “Empty draft”: it has no steps, and a Blueprint needs at least one to deploy. Add a step in Jamf and export again to include it."])
        // Without the attribute at all, or null, it has no steps either.
        #expect(!PluginRefusals.hasSteps(#"resource "jamfplatform_blueprints_blueprint" "a" {\#n  name = "A"\#n}"#))
        #expect(!PluginRefusals.hasSteps(#"resource "jamfplatform_blueprints_blueprint" "a" {\#n  component_blocks = null\#n}"#))
    }

    @Test("A signed profile is left out with a note; a plist one stays, inline or in a file")
    func signedProfileIsLeftOut() {
        let inlineXML = Self.fileProfile.replacingOccurrences(
            of: #"file("${path.module}/support_files/macos_configuration_profiles/plain.mobileconfig")"#,
            with: #""<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"></plist>""#)
        let pem = Self.signedProfile.replacingOccurrences(of: "MIAGCSqG", with: "-----BEGIN PKCS7-----\\nMIAGCSqG")
            .replacingOccurrences(of: "signed\"", with: "pem\"")
        let result = PluginRefusals.cleaned([Self.signedProfile, Self.fileProfile, inlineXML, pem].joined(separator: "\n\n"))
        #expect(result.leftOut == ["jamfplatform_pro_macos_configuration_profile.signed",
                                   "jamfplatform_pro_macos_configuration_profile.pem"])
        #expect(result.text.contains("Plain Restrictions"))
        #expect(result.text.contains("<?xml"))
        #expect(result.notes.first == "Left out the configuration profile “Signed Restrictions”: it is signed, and only unsigned profiles deploy. Upload an unsigned copy in Jamf Pro and export again to include it.")
        let mobile = Self.signedProfile.replacingOccurrences(of: "pro_macos_configuration_profile", with: "pro_mobile_device_configuration_profile")
        #expect(PluginRefusals.cleaned(mobile).notes.first?.hasPrefix("Left out the mobile device configuration profile") == true)
    }

    @Test("A Disable FileVault account action is left out; the policy's other accounts stay")
    func disableFileVaultIsLeftOut() {
        let text = Self.policy("""
            [{
                action   = "Create"
                username = "support"
                realname = "Support, {IT}"
              }, {
                action   = "DisableFileVault"
                username = "former"
              }, {
                action   = "Delete"
                username = "old"
              }]
            """)
        let result = PluginRefusals.cleaned(text)
        #expect(result.leftOut.isEmpty)
        #expect(!result.text.contains("DisableFileVault"))
        #expect(result.text.contains(#"username = "support""#))
        #expect(result.text.contains(#"username = "old""#))
        #expect(result.text.contains(#"realname = "Support, {IT}""#))
        #expect(result.text.contains(#"frequency = "Once per computer""#))
        #expect(result.notes == ["Left out the Disable FileVault account action of the policy “Account Maintenance”: Jamf Pro keeps it only when it’s set in Jamf Pro itself. Set it there again if the policy needs it."])
        #expect((try? ExportedObjectInventory.checkedTopLevelBlocks(in: result.text))?.count == 1)
    }

    @Test("With only a Disable FileVault action, the accounts list goes")
    func onlyDisableFileVault() {
        let result = PluginRefusals.cleaned(Self.policy("""
            [{
                action   = "DisableFileVault"
                username = "former"
              }]
            """))
        #expect(!result.text.contains("local_accounts"))
        #expect(result.text.contains(#"frequency = "Once per computer""#))
        #expect(result.notes.count == 1)
    }

    @Test("An empty pop-up list is dropped from an extension attribute that isn't a pop-up menu")
    func emptyPopupChoices() {
        let text = """
            resource "jamfplatform_pro_computer_extension_attribute" "text" {
              name               = "Asset Tag"
              input_type         = "TEXT"
              popup_menu_choices = []
            }

            resource "jamfplatform_pro_computer_extension_attribute" "popup" {
              name               = "Owner"
              input_type         = "POPUP"
              popup_menu_choices = []
            }

            resource "jamfplatform_pro_user_extension_attribute" "user" {
              name               = "Badge"
              input_type         = "Text Field"
              popup_menu_choices = []
            }

            resource "jamfplatform_pro_mobile_device_extension_attribute" "choices" {
              name               = "Cart"
              input_type         = "TEXT"
              popup_menu_choices = ["A"]
            }
            """
        let result = PluginRefusals.cleaned(text)
        let blocks = ExportedObjectInventory.topLevelBlocks(in: result.text)
        #expect(blocks.count == 4)
        #expect(!blocks[0].contains("popup_menu_choices"))
        #expect(blocks[1].contains("popup_menu_choices = []"))
        #expect(!blocks[2].contains("popup_menu_choices"))
        #expect(blocks[3].contains(#"popup_menu_choices = ["A"]"#))
        #expect(result.notes.isEmpty)
    }

    @Test("Other content is passed on unchanged")
    func untouched() {
        let text = Self.blueprint + "\n\n" + Self.fileProfile + "\n"
        let result = PluginRefusals.cleaned(text)
        #expect(result.text == text)
        #expect(result.notes.isEmpty && result.leftOut.isEmpty)
    }

    @Test("Adopt: objects that can't deploy are found by address; settings are cleaned in place")
    func adoptDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "refusals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data((Self.emptyBlueprint + "\n\n" + Self.signedProfile + "\n").utf8).write(to: dir.appending(path: "main.tf"))
        let policy = Self.policy(#"[{\#n    action   = "DisableFileVault"\#n    username = "former"\#n  }]"#) + "\n"
        try Data(policy.utf8).write(to: dir.appending(path: "pro_policy.tf"))

        let leftOut = PluginRefusals.objectsLeftOut(in: dir)
        #expect(Set(leftOut.keys) == ["jamfplatform_blueprints_blueprint.empty",
                                      "jamfplatform_pro_macos_configuration_profile.signed"])
        let notes = try PluginRefusals.cleanSettings(directory: dir)
        #expect(notes.count == 1)
        let cleaned = try String(contentsOf: dir.appending(path: "pro_policy.tf"), encoding: .utf8)
        #expect(!cleaned.contains("local_accounts"))
        // Objects are left out by the adopt selection, not by cleanSettings.
        #expect(try String(contentsOf: dir.appending(path: "main.tf"), encoding: .utf8).contains("Empty draft"))
    }
}

@Suite("Values Jamf hides in Blueprints")
struct MaskedBlueprintValueTests {
    @Test("Each hidden value becomes a secret setting of its own")
    func eachMaskIsASetting() {
        let input = [(name: "blueprints.tf", text: PluginRefusalsTests.blueprint.replacingOccurrences(
            of: "\"Office Wi-Fi\"", with: "\"${var.name_prefix}Office Wi-Fi\"") + "\n")]
        let result = BlockCapture.planMaskedValueSettings(fileTexts: input, taken: ["secret_office_wi_fi_password"])
        #expect(result.settings.map(\.key) == ["secret_office_wi_fi_password_2", "secret_office_wi_fi_username",
                                               "secret_office_wi_fi_userpassword"])
        #expect(result.settings.map(\.title) == ["“Password” in Blueprint “Office Wi-Fi”", "“UserName” in Blueprint “Office Wi-Fi”",
                                                 "“UserPassword” in Blueprint “Office Wi-Fi”"])
        #expect(result.settings.allSatisfy { $0.rule == BlockCapture.maskedValueRule && $0.objectDescription == "Blueprint “Office Wi-Fi”" })
        let text = result.fileTexts[0].text
        #expect(!text.contains("****"))
        #expect(text.contains("Password       = var.secret_office_wi_fi_password_2"))
        #expect(text.contains(#""UserName"     = var.secret_office_wi_fi_username"#))
        #expect(text.contains("UserPassword = var.secret_office_wi_fi_userpassword"))
        #expect(result.warnings.isEmpty)
    }

    /// As the export writes it: attributes in alphabetical order, so the
    /// steps (with names of their own) come before the Blueprint's name.
    @Test("The Blueprint's own name is read, not its first step's")
    func ownNameAfterSteps() throws {
        let block = """
            resource "jamfplatform_blueprints_blueprint" "wifi" {
              component_blocks = [{
                name = "Wi-Fi"
                legacy_payloads = [{
                  payload_type = "com.apple.wifi.managed"
                  settings = jsonencode({
                    Password = "**********"
                    SSID_STR = "Office"
                  })
                }]
              }]
              deployed    = false
              description = "Name: {braces} [in] a string"
              name        = "Office Wi-Fi"
            }
            """
        #expect(PluginRefusals.objectName(in: block) == "Office Wi-Fi")
        #expect(ExportedObjectInventory.displayName(in: block) == "Office Wi-Fi")
        let masked = BlockCapture.planMaskedValueSettings(fileTexts: [(name: "blueprints.tf", text: block + "\n")], taken: [])
        #expect(masked.settings.map(\.title) == ["“Password” in Blueprint “Office Wi-Fi”"])

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = """
            resource "jamfplatform_pro_script" "tidy" {
              category_id     = "-1"
              script_contents = <<-EOT
                #!/bin/zsh
                tidy() {
                  name = "not this"
                EOT
              name            = "Tidy Up"
            }
            """
        let text = [block, script, PluginRefusalsTests.signedProfile].joined(separator: "\n\n") + "\n"
        try Data(text.utf8).write(to: directory.appending(path: "main.tf"))
        let names = try ExportedObjectInventory.scan(directory: directory).map(\.displayName)
        #expect(names == ["Office Wi-Fi", "Signed Restrictions", "Tidy Up"])
    }

    @Test("A mask inside a JSON string can't be replaced and is named in a warning")
    func maskInAJSONString() {
        let text = #"""
            resource "jamfplatform_blueprints_blueprint" "raw" {
              name = "Raw"
              component_blocks = [{
                raw_component = [{
                  configuration = { payloadContent = "[{\"Password\":\"**********\"}]" }
                }]
              }]
            }
            """#
        let result = BlockCapture.planMaskedValueSettings(fileTexts: [(name: "raw.tf", text: text)], taken: [])
        #expect(result.settings.isEmpty)
        #expect(result.warnings.count == 1)
    }

    @Test("Asterisks outside Blueprints, and short runs, are left alone")
    func otherObjectsUntouched() {
        let script = """
            resource "jamfplatform_pro_script" "stars" {
              name            = "Stars"
              script_contents = "echo '**********'"
              notes           = "***"
            }
            """
        let result = BlockCapture.planMaskedValueSettings(fileTexts: [(name: "s.tf", text: script)], taken: [])
        #expect(result.settings.isEmpty)
        #expect(result.fileTexts[0].text == script)
        #expect(BlockCapture.isMask("****") && !BlockCapture.isMask("***") && !BlockCapture.isMask("**x*"))
    }
}

@Suite("Capturing what jamfplatform 1.12.0 changed")
struct CaptureRefusalsTests {
    static func export() throws -> (source: URL, catalog: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-112-\(UUID().uuidString)")
        let source = root.appending(path: "export")
        let catalog = root.appending(path: "catalog")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
        try Data((PluginRefusalsTests.emptyBlueprint + "\n\n" + PluginRefusalsTests.blueprint + "\n").utf8)
            .write(to: source.appending(path: "blueprints_blueprint.tf"))
        try Data(#"""
            import {
              to = jamfplatform_blueprints_blueprint.empty
              id = "0b1c"
            }
            """#.utf8).write(to: source.appending(path: "blueprints_blueprint_import.tf"))
        try Data(#"""
            resource "jamfplatform_pro_computer_check_in_settings" "singleton" {
              check_in_frequency                  = 15
              allow_network_state_change_triggers = true
            }
            """#.utf8).write(to: source.appending(path: "pro_computer_check_in_settings.tf"))
        try Data(#"""
            resource "jamfplatform_pro_category" "tools" {
              name     = "Tools"
              priority = 9
            }
            """#.utf8).write(to: source.appending(path: "pro_category.tf"))
        try Data("""
            | Resource | Permissions |
            |---|---|
            | `jamfplatform_blueprints_blueprint` | `blueprints:read` |
            | `jamfplatform_pro_computer_check_in_settings` | `computer-check-in:read` |
            | `jamfplatform_pro_category` | `categories:read` `self-service:read` |
            """.utf8).write(to: source.appending(path: "PERMISSIONS.md"))
        return (source, catalog)
    }

    @Test("Capture leaves out the empty Blueprint, asks for hidden values, and lists the new permissions")
    func capture() throws {
        let (source, catalog) = try Self.export()
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let result = try BlockCapture.capture(BlockCapture.Request(
            blockID: "office", name: "Office", summary: "Captured.", namePrefix: "",
            sourceDirectory: source, catalogRootDirectory: catalog))
        #expect(result.objectCount == 3)
        #expect(result.warnings.contains { $0.hasPrefix("Left out the Blueprint “Empty draft”") })
        #expect(result.secretSettings.filter { $0.rule == BlockCapture.maskedValueRule }.count == 3)

        let folder = catalog.appending(path: "blocks/office")
        let configuration = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "tf" }
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        #expect(!configuration.contains("Empty draft"))
        #expect(!configuration.contains("****"))
        #expect(configuration.contains(#"variable "secret_office_wi_fi_password""#))
        #expect(configuration.contains("sensitive   = true"))

        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "block.json"))) as? [String: Any]
        let permissions = Set(json?["permissions"] as? [String] ?? [])
        #expect(permissions.isSuperset(of: ["policies:read", "policies:update", "self-service:read",
                                            "computer-check-in:read", "computer-check-in:update"]))
        #expect(!permissions.contains("self-service:create") && !permissions.contains("self-service:delete"))
    }
}

// jamfplatform 1.12.0's plan-time refusals people can meet, as the engine
// prints them (titles and details from the plugin's source).
@Suite("jamfplatform 1.12.0 refusals, translated")
struct JamfPlatform112RefusalTests {
    @Test func emojiInAName() {
        let raw = """
        Error: Character not supported by Jamf Pro

          with jamfplatform_pro_policy.welcome,
          on pro_policy.tf line 2, in resource "jamfplatform_pro_policy" "welcome":
           2:   name = "Welcome 👋"

        Jamf Pro cannot store characters above U+FFFF, such as emoji, and would replace each one with "\u{FFFD}". The first one in this value is U+1F44B ("👋"). Remove it and any others.
        """
        let translated = ErrorTranslation.translate(raw)
        #expect(translated.message == "A name or value holds a character Jamf Pro can’t store, such as an emoji.")
        #expect(translated.hint?.contains("Remove the emoji") == true)
    }

    @Test func hiddenPasswordInABlueprint() {
        let raw = """
        Error: Legacy payload setting holds a redacted value

          with jamfplatform_blueprints_blueprint.wifi,

        Password in this com.apple.wifi.managed payload holds the asterisks Jamf shows in place of a credential. An imported blueprint and a generated configuration carry them because the real value cannot be read back. Replace them with the real value. Left unchanged, the asterisks could be saved as the credential the next time the blueprint is written.
        """
        let translated = ErrorTranslation.translate(raw)
        #expect(translated.message.contains("changing its steps needs the real value"))
        #expect(translated.hint?.contains("Check for Changes") == true)
        #expect(translated.hint?.contains("secret setting") == true)
    }

    @Test func licensesWithoutALocation() {
        let raw = """
        Error: Volume purchasing location required

          with jamfplatform_pro_mac_app_store_app.keynote,

        Jamf Pro assigns device-based licenses only from a volume purchasing location. Set `vpp_admin_account_id` to the ID of the location that holds this app, or set `assign_vpp_device_based_licenses = false`.
        """
        let translated = ErrorTranslation.translate(raw)
        #expect(translated.message.hasPrefix("A Mac App Store app assigns device-based licenses"))
        #expect(translated.hint?.contains("assign_vpp_device_based_licenses") == true)
    }

    /// The refusals no one meets from the app's own content stay untranslated
    /// detail of their own: the export leaves the objects out first.
    @Test func leftOutRefusalsNeedNoEntry() {
        #expect(ErrorTranslation.translateIfKnown("Error: Signed configuration profiles are not supported") == nil)
        #expect(ErrorTranslation.translateIfKnown("Error: Disable FileVault account action not supported") == nil)
    }
}

@Suite("Add a Custom Object")
struct CustomObjectTypeTests {
    /// jamfplatform 1.12.0 made both tokens optional, so the types pass the
    /// form check; Jamf still can't create either without its token.
    @Test("Token-holding types aren't offered, even with their token optional")
    func tokenTypesAreLeftOut() {
        func type(_ name: String) -> ProviderSchemaCatalog.ResourceType {
            ProviderSchemaCatalog.ResourceType(name: name, providerAddress: "registry.opentofu.org/jamf/jamfplatform", attributes: [
                .init(name: "name", kind: .string, required: true, optional: false, computed: false,
                      sensitive: false, description: ""),
                .init(name: "service_token", kind: .string, required: false, optional: true, computed: false,
                      sensitive: true, description: ""),
            ])
        }
        #expect(type("jamfplatform_pro_building").isOfferedAsCustomObject)
        #expect(!type("jamfplatform_pro_automated_device_enrollment").isOfferedAsCustomObject)
        #expect(!type("jamfplatform_pro_volume_purchasing_location").isOfferedAsCustomObject)
        #expect(type("jamfplatform_pro_volume_purchasing_location").isFormEditable)
    }
}
