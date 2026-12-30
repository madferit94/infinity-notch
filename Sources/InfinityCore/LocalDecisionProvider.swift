import Foundation

/// Extracts verbatim proposals from a short user declaration. No network, paraphrasing or model call.
struct LocalDecisionProvider: SemanticDecisionProvider {
    // A period inside an identifier (Node.js) is distinct from a new sentence.
    private static let word = #"(?:[\p{L}\p{M}\p{N} _/+’'-]|\.(?=[\p{L}\p{N}]))"#
    private static let firstCharacter = #"[\p{L}\p{N}]"#
    // The expression for a commitment is intentionally narrower than ordinary future tense.
    private static let english = englishDeclaration(verbs: #"decided (?:not to|to|on)|chose|agreed to"#)
    private static let englishFinal = englishDeclaration(verbs: "will")
    private static func englishDeclaration(verbs: String) -> NSRegularExpression {
        let action = #"(?!because\b)\#(firstCharacter)(?:(?! because\b)\#(word))*?"#
        let cause = firstCharacter + word + "*"
        return try! NSRegularExpression(pattern: #"\A((?:we|I) (?:\#(verbs)) \#(action))(?: because (\#(cause)))?\z"#,
                                        options: .caseInsensitive)
    }
    private static let boundary = try! NSRegularExpression(pattern: #"\.\s+|[\r\n]+"#)
    private static let korean = try! NSRegularExpression(pattern:
        #"\A(?:("# + word + #"+? 때문에),? +)?("# + word + #"+?기로 (?:했|정했|결정했)(?:습니다|어요|다))\z"#)
    private static let intention = try! NSRegularExpression(pattern: #"\A("# + word + #"+겠습니다)\z"#)
    private static let conclusion = try! NSRegularExpression(pattern: #"\A("# + word + #"+(?:한다|둔다|쓴다|뺀다))\z"#)
    private static let reason = try! NSRegularExpression(pattern:
        #"\A(?:이유는 +("# + firstCharacter + word + #"*)|(그래야 +"# + firstCharacter + word + #"*|"# +
        word + #"+(?:때문입니다|때문이다|위해서다|위해서입니다)))\z"#)

    // A preamble must introduce our conclusion or a comparison. Arbitrary surrounding prose,
    // quoted instructions and subsequent corrections cannot be discarded by the parser.
    private static let comparison = try! NSRegularExpression(pattern:
        #"\A(?:[가-힣0-9 ]{1,24}(?:안|대안|방식|옵션|방법|설정)(?:을|를) (?:비교|검토)(?:했|해 봤)|(?:비교|검토)를 (?:마쳤|끝냈))(?:습니다|어요|다)\z"#)
    private static let externalAttribution = try! NSRegularExpression(pattern:
        #"(?:예를 (?:들어|들면)|(?:예시|예문|등장인물|가상(?:의|으로)|교재 속|소설 속|가령)|(?:다른|타|별도|이전|외부|상대|이웃) *(?:팀|조직|프로젝트|부서|회사|저장소)(?:에서|에선|은|는|이|가|도)|(?:동료|고객|상대방|감독|그들|그녀|그 사람|담당자|선수)(?:은|는|이|가) |(?:라면|다면|하면|되면|있으면|없으면) )"#)

    func propose(from input: [SemanticInput]) -> [DecisionProposal] {
        input.compactMap { source in
            guard source.eventType == .promptSubmitted, source.verification == .userStated,
                  let (statement, reason) = Self.declaration(in: source.text) else { return nil }
            // Keep separately stated reasons separate. Two topics are never merged by vocabulary alone.
            let key = DecisionResolver.norm(statement) + "\n" + DecisionResolver.norm(reason ?? "")
            let topic = "candidate." + Hashing.sha256Hex(key).prefix(20)
            return DecisionProposal(topic: topic, statement: statement, reason: reason, sources: [source.deliveryId])
        }
    }

    private static func declaration(in raw: String) -> (String, String?)? {
        guard raw.utf8.count <= 2048, !DecisionResolver.needsReview(raw) else { return nil }
        let lines = raw.split(whereSeparator: \.isNewline)
        guard !lines.contains(where: { line in
            !line.allSatisfy(\.isWhitespace) && (line.hasPrefix("    ") || line.prefix(while: \.isWhitespace).contains("\t"))
        }) else { return nil }

        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.last == "." { text.removeLast() }
        let separated = boundary.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
        var clauses = separated.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }[...]
        guard let first = clauses.first else { return nil }
        var framed = false
        if ["결론은 이렇다", "결론은 이렇습니다", "최종 결정은 다음과 같습니다"].contains(first) {
            framed = true
            clauses = clauses.dropFirst()
        } else if matches(comparison, first) != nil, matches(externalAttribution, first) == nil {
            clauses = clauses.dropFirst()
        }
        guard (1...2).contains(clauses.count), var body = clauses.first else { return nil }
        for marker in ["Final decision:", "최종 결정:", "결론:"] where body.lowercased().hasPrefix(marker.lowercased()) {
            framed = true
            body = String(body.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            break
        }

        let explanation: String?
        if clauses.count == 2, let tail = clauses.last {
            guard let parts = matches(reason, tail) else { return nil }
            explanation = parts[1] ?? parts[2]
        } else { explanation = nil }

        if let parts = matches(english, body) ?? (framed ? matches(englishFinal, body) : nil),
           let statement = parts[1] {
            guard explanation == nil || parts[2] == nil else { return nil }
            return (statement, parts[2] ?? explanation)
        }
        guard matches(externalAttribution, body) == nil else { return nil }
        if let parts = matches(korean, body), let statement = parts[2] {
            guard explanation == nil || parts[1] == nil else { return nil }
            return (statement, parts[1] ?? explanation)
        }
        if (framed || explanation != nil), matches(intention, body) != nil { return (body, explanation) }
        if framed, matches(conclusion, body) != nil { return (body, explanation) }
        return nil
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> [String?]? {
        let string = text as NSString
        guard let match = expression.firstMatch(in: text, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (0..<match.numberOfRanges).map {
            let range = match.range(at: $0)
            return range.location == NSNotFound ? nil : string.substring(with: range)
        }
    }
}
