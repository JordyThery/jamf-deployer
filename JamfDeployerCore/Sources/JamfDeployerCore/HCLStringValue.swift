import Foundation

/// The value an HCL string stands for, from its text in a file. An
/// environment variable (`TF_VAR_…`) is taken literally by the engine, so a
/// secret read out of a configuration must be unescaped before it's kept.
public nonisolated enum HCLStringValue {
    /// The text between the quotes of `"…"`, unescaped: `\\`, `\"`, `\n`,
    /// `\r`, `\t`, `\uXXXX`, `\UXXXXXXXX`, and the template escapes `$${`
    /// and `%%{`. An escape HCL doesn't know is kept as written.
    public static func quoted(_ escaped: String) -> String {
        let characters = Array(escaped)
        var result = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            guard character == "\\", index + 1 < characters.count else {
                result.append(character)
                index += 1
                continue
            }
            let next = characters[index + 1]
            switch next {
            case "\\", "\"":
                result.append(next)
                index += 2
            case "n":
                result.append("\n")
                index += 2
            case "r":
                result.append("\r")
                index += 2
            case "t":
                result.append("\t")
                index += 2
            case "u", "U":
                let count = next == "u" ? 4 : 8
                let start = index + 2
                if start + count <= characters.count,
                   let code = UInt32(String(characters[start..<(start + count)]), radix: 16),
                   let scalar = Unicode.Scalar(code) {
                    result.unicodeScalars.append(scalar)
                    index = start + count
                } else {
                    result.append(character)
                    index += 1
                }
            default:
                result.append(character)
                index += 1
            }
        }
        return template(result)
    }

    /// Heredoc text: only the template escapes apply there.
    public static func template(_ text: String) -> String {
        text.replacingOccurrences(of: "$${", with: "${")
            .replacingOccurrences(of: "%%{", with: "%{")
    }
}
