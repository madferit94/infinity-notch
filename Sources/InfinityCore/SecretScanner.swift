import Foundation

/// Best-effort secret redaction (SECURITY_PRIVACY §2.4). Not a guarantee: short free-form passwords
/// without a recognizable pattern can pass. Projects can choose `metadata_only` to avoid free text.
public enum SecretScanner {
    struct Rule { let name: String; let regex: NSRegularExpression }

    private static func r(_ name: String, _ pattern: String, _ opts: NSRegularExpression.Options = []) -> Rule {
        Rule(name: name, regex: try! NSRegularExpression(pattern: pattern, options: opts))
    }

    static let rules: [Rule] = [
        r("private_key", "-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)"),
        r("anthropic_key", "sk-ant-[A-Za-z0-9_\\-]{8,}"),
        r("openai_key", "sk-[A-Za-z0-9_\\-]{16,}"),
        r("github_token", "(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}"),
        r("aws_access_key", "AKIA[0-9A-Z]{12,}"),
        r("slack_token", "xox[baprs]-[A-Za-z0-9-]{10,}"),
        r("jwt", "eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}"),
        r("auth_header", #"\b(?:proxy-)?authorization\s*[:=]\s*[^\r\n]+"#, [.caseInsensitive]),
        r("bearer", #"\bbearer\s+[A-Za-z0-9._~+/=\-]+"#, [.caseInsensitive]),
        r("assignment", #"\b[A-Za-z0-9_]*(?:api[_-]?key|secret|token|password|passwd|pass|pwd)[A-Za-z0-9_]*\s*[:=]\s*(?:"(?:\\.|[^"\\])*(?:"|$)|'(?:\\.|[^'\\])*(?:'|$)|\S+)"#, [.caseInsensitive]),
        // '/' excluded so long file paths are not treated as secrets.
        r("high_entropy", "(?<![A-Za-z0-9])[A-Za-z0-9+_\\-]{40,}"),
    ]

    /// Commands that are dropped entirely (only the tool name is kept).
    static let sensitiveCommand = try! NSRegularExpression(pattern:
        "(--password|\\s-p[^\\s]+|\\b[A-Z_]*(PASS|TOKEN|SECRET|KEY)[A-Z_]*=|security\\s+find-(generic|internet)-password|\\.env\\b|\\.pem\\b|id_(rsa|ed25519|ecdsa)|\\.ssh/|\\.aws/|credentials|\\.config/gcloud|\\.netrc|keychain)",
        options: [.caseInsensitive])

    static let sensitivePath = try! NSRegularExpression(pattern:
        "(^|/)(\\.env[^/]*|\\.ssh|\\.aws|\\.gnupg|\\.netrc|credentials[^/]*|[^/]*\\.pem|id_(rsa|ed25519|ecdsa)[^/]*|\\.config/gcloud)(/|$)",
        options: [.caseInsensitive])

    public struct Result: Equatable { public let text: String; public let count: Int; public let rules: [String] }

    public static func redact(_ input: String) -> Result {
        var text = input
        var count = 0
        var hit: [String] = []
        for rule in rules {
            let range = NSRange(text.startIndex..., in: text)
            let matches = rule.regex.matches(in: text, range: range)
            guard !matches.isEmpty else { continue }
            count += matches.count
            hit.append(rule.name)
            text = rule.regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                       withTemplate: "«REDACTED:\(rule.name)»")
        }
        return Result(text: text, count: count, rules: hit)
    }

    public static func isSensitiveCommand(_ cmd: String) -> Bool {
        sensitiveCommand.firstMatch(in: cmd, range: NSRange(cmd.startIndex..., in: cmd)) != nil
    }

    public static func isSensitivePath(_ path: String) -> Bool {
        sensitivePath.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

    /// Truncate to at most `maxBytes` UTF-8 bytes on a character boundary.
    public static func truncate(_ s: String, maxBytes: Int) -> String {
        if s.utf8.count <= maxBytes { return s }
        var out = ""
        var used = 0
        for ch in s {
            let n = String(ch).utf8.count
            if used + n > maxBytes - 3 { break }
            out.append(ch); used += n
        }
        return out + "…"
    }
}
