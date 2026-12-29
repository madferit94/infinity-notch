import Foundation

/// Best-effort secret redaction (SECURITY_PRIVACY §2.4). Not a guarantee: short free-form passwords
/// without a recognizable pattern can pass. Projects can choose `metadata_only` to avoid free text.
public enum SecretScanner {
    struct Rule { let name: String; let regex: NSRegularExpression }

    private static func r(_ name: String, _ pattern: String, _ opts: NSRegularExpression.Options = []) -> Rule {
        Rule(name: name, regex: try! NSRegularExpression(pattern: pattern, options: opts))
    }

    static let rules: [Rule] = [
        // PGP calls its armor "PRIVATE KEY BLOCK".
        r("private_key", "-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----[\\s\\S]*?(-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|$)"),
        r("anthropic_key", "sk-ant-[A-Za-z0-9_\\-]{8,}"),
        r("openai_key", "sk-[A-Za-z0-9_\\-]{16,}"),
        r("github_token", "(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}"),
        r("aws_access_key", "(?:AKIA|ASIA)[0-9A-Z]{12,}"),
        r("slack_token", "xox[baprs]-[A-Za-z0-9-]{10,}"),
        // Tokens shorter than the long-string rule below, known by how they start.
        r("gitlab_token", "glpat-[A-Za-z0-9_\\-]{20,}"),
        r("google_api_key", "AIza[0-9A-Za-z_\\-]{35}"),
        r("huggingface_token", "\\bhf_[A-Za-z0-9]{30,}"),
        r("stripe_key", "\\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"),
        r("slack_webhook", "https://hooks\\.slack\\.com/services/[A-Za-z0-9/_\\-]+"),
        r("telegram_token", "\\b[0-9]{8,10}:[A-Za-z0-9_\\-]{35}\\b"),
        r("jwt", "eyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}"),
        r("auth_header", #"\b(?:proxy-)?authorization\s*[:=]\s*[^\r\n]+"#, [.caseInsensitive]),
        r("bearer", #"\bbearer\s+[A-Za-z0-9._~+/=\-]+"#, [.caseInsensitive]),
        // The password of `scheme://user:password@host`; the rest of the address stays readable.
        r("url_password", #"(?<=://[^\s:/@]{1,64}:)[^\s/@]+(?=@)"#),
        // `--token X`, `--api-key=X`: a value handed to a flag whose name says what it is.
        r("flag_value", #"(?<![A-Za-z0-9])--?[a-z0-9-]*(?:token(?!s|iz)|api-?key|secret|password|passwd|pwd)[a-z0-9-]*(?:=|\s+)(?:"[^"]*"|'[^']*'|[^\s-]\S*)"#, [.caseInsensitive]),
        // `name=value`, `name: value` and the quoted name of JSON (`"password": "…"`).
        r("assignment", #"\b[A-Za-z0-9_]*(?:(?:api|private|access|master|encryption|signing|auth|ssh|license)[_-]?key|secret|token|password|passwd|pass|pwd)[A-Za-z0-9_]*["']?\s*[:=]\s*(?:"(?:\\.|[^"\\])*(?:"|$)|'(?:\\.|[^'\\])*(?:'|$)|\S+)"#, [.caseInsensitive]),
        // Said in Korean, only with a colon or equals sign: "비밀번호 틀렸을 때" is an ordinary sentence.
        r("assignment", #"(?:비밀번호|비번|암호|패스워드)\s*[:=：]\s*\S+"#),
        // '/' excluded so long file paths are not treated as secrets.
        r("high_entropy", "(?<![A-Za-z0-9])[A-Za-z0-9+_\\-]{40,}"),
    ]

    /// Commands that are dropped entirely (only the tool name is kept).
    ///
    /// Three parts were narrowed on 2026-12-29 after real sessions lost their main work command to them:
    /// - `-pVALUE` counts only for programs that take a password that way. Before, `find -path`, `-print`,
    ///   `mkdir -pv` and `ps -p123` dropped the command.
    /// - `NAME=` with PASS, TOKEN, SECRET or KEY counts only when the name is written in capitals, as environment
    ///   variables are. Before, `sorted(xs, key=…)` inside a script dropped it. Lower-case `password=…` and the
    ///   like are still masked as values by the rules above.
    /// - `.env` counts as a file name, not as the `process.env` of JavaScript.
    static let sensitiveCommand = try! NSRegularExpression(pattern: [
        "--password",
        #"\b(?:mysql\w*|mariadb[\w-]*|mycli|7z[ar]?)\b[^\n;|&]*\s(?-i:-p)[^\s]+"#,
        #"\b(?:sshpass|mongo\w*)\b[^\n;|&]*\s(?-i:-p)\s*\S+"#,
        #"\b(?:un)?zip\b[^\n;|&]*\s(?-i:-P)\s*\S+"#,
        #"\bdocker\s+login\b[^\n;|&]*\s(?-i:-p)\b"#,
        #"\bcurl\b[^\n;|&]*\s(?:(?-i:-u)|--user)[\s=]*[^\s:]+:\S+"#,
        #"(?-i:(?<![A-Za-z0-9_])[A-Z][A-Z0-9_]*(?:PASS|TOKEN|SECRET|KEY)[A-Z0-9_]*=|(?<![A-Za-z0-9_])(?:PASS|TOKEN|SECRET|KEY)[A-Z0-9_]*=)"#,
        #"security\s+find-(?:generic|internet)-password"#,
        #"(?<![A-Za-z0-9_$\])])\.env\b"#,
        #"(?<!process)(?<!import\.meta)\.env(?=\s|$|['"])"#,
        #"\.pem\b"#, "id_(?:rsa|ed25519|ecdsa)", #"\.ssh/"#, #"\.aws/"#, "credentials", #"\.config/gcloud"#, #"\.netrc"#, "keychain",
    ].joined(separator: "|"), options: [.caseInsensitive])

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
