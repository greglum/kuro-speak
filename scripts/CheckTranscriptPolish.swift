import Foundation

func runTranscriptPolishChecks() throws {
    func expect(_ text: String, _ expected: String, options: TranscriptPolish.Options = .init()) throws {
        let actual = TranscriptPolish.apply(text, options: options)
        guard actual == expected else {
            throw TranscriptFixtureError(message: "Expected \(expected.debugDescription), got \(actual.debugDescription)")
        }
    }

    try expect("Please review the Swift project.", "Please review the Swift project.")
    try expect(" \tplease do not send that draft \n", "please do not send that draft")
    let dictionary: TranscriptPolish.Options = .init(rules: [
        .init(trigger: " api ", replacement: "API"),
        .init(trigger: "api client", replacement: "SDK"),
        .init(trigger: "SDK", replacement: "kit", caseSensitive: true),
        .init(trigger: "rapid", replacement: "fast", enabled: false),
        .init(trigger: " \n", replacement: "ignored"),
    ])
    try expect(
        "use API client, api, rapid api_key api_v2 api-test caféapi apiβ api٣ SDK sdk",
        "use SDK, API, rapid api_key api_v2 api-test caféapi apiβ api٣ kit sdk",
        options: dictionary
    )
    let protectedText = "`api` /tmp/api src/api https://example.com/api api.swift"
    try expect(protectedText, protectedText, options: dictionary)
    try expect(
        "`api` /tmp/api https://example.com/api.",
        "code /new/path https://example.com/v2.",
        options: .init(rules: [
            .init(trigger: "`api`", replacement: "code"),
            .init(trigger: "/tmp/api", replacement: "/new/path"),
            .init(trigger: "https://example.com/api", replacement: "https://example.com/v2"),
        ])
    )
    try expect(
        "insert checklist now", "insert um, review\n- do not send now",
        options: .init(rules: [.init(trigger: "checklist", replacement: "um, review\n- do not send", isSnippet: true)],
                       removeFillers: true, capitalizeSentences: false)
    )

    let fillers: TranscriptPolish.Options = .init(removeFillers: true)
    try expect(
        "Um, uh please  do not change `um_count` camelCaseVar snake_case_name /tmp/um/file.swift https://example.com/uh 42 or v1.0. \nerm, actually just like so",
        "please  do not change `um_count` camelCaseVar snake_case_name /tmp/um/file.swift https://example.com/uh 42 or v1.0. \nactually just like so",
        options: fillers
    )
    try expect("well, um, leave it uh.\numm\n`` um ` uh ``", "well, leave it.\n\n`` um ` uh ``", options: fillers)

    for (source, expected) in [
        ("Hello, um.", "Hello."),
        ("Hello, um", "Hello"),
        ("Hello, um!", "Hello!"),
        ("Hello, um?", "Hello?"),
        ("Hello, um; world", "Hello; world"),
        ("Hello. Um.", "Hello."),
        ("Um.", ""),
        ("Hello, um, world", "Hello, world"),
        ("Hello, um,world", "Hello, world"),
        ("Hello ,  um : world", "Hello: world"),
        ("Hello, um\nworld", "Hello\nworld"),
        ("(hello, um )", "(hello)"),
        ("(um, hello)", "(hello)"),
        ("\"um, hello\"", "\"hello\""),
        ("run --mode=um --out=/tmp/um", "run --mode=um --out=/tmp/um"),
        ("I went to the ER yesterday", "I went to the ER yesterday"),
        ("UM, UH and ERM stay. Um, erm go", "UM, UH and ERM stay. go"),
    ] {
        try expect(source, expected, options: fillers)
    }

    let emptyRule = TranscriptPolish.Options(rules: [.init(trigger: "like", replacement: "")])
    try expect("I like pizza", "I pizza", options: emptyRule)
    try expect("euh ? oui", "! oui", options: .init(rules: [.init(trigger: "euh", replacement: ""), .init(trigger: "?", replacement: "!")]))

    let fillersAndCapitals = TranscriptPolish.Options(removeFillers: true, capitalizeSentences: true)
    try expect("Um, hello", "Hello", options: fillersAndCapitals)
    try expect("(um, hello)", "(Hello)", options: fillersAndCapitals)
    try expect(
        "sig next sentence", "Best,\nGreg. Next sentence",
        options: .init(rules: [.init(trigger: "sig", replacement: "Best,\nGreg.", isSnippet: true)],
                       capitalizeSentences: true)
    )

    let capitals: TranscriptPolish.Options = .init(capitalizeSentences: true)
    try expect("use a tool, e.g. the linter. apples vs. oranges. mail greg@example.com. greg@example.com works.",
               "Use a tool, e.g. the linter. Apples vs. oranges. Mail greg@example.com. greg@example.com works.", options: capitals)
    try expect("apples versus oranges. thanks see you", "Apples vs. oranges. Thanks. See you", options: .init(
        rules: [.init(trigger: "versus", replacement: "vs."), .init(trigger: "thanks", replacement: "Thanks.")], capitalizeSentences: true))
    try expect("follow @maria and maria on #nyc and #2fa, issue #1", "follow @maria and María on #nyc and #2fa, issue #one", options: .init(rules: [
        .init(trigger: "maria", replacement: "María"), .init(trigger: "nyc", replacement: "New York City"),
        .init(trigger: "2fa", replacement: "two-factor"), .init(trigger: "1", replacement: "one")]))
    try expect("support mail support@example.com", "help mail support@example.com", options: .init(rules: [.init(trigger: "support", replacement: "help")]))
    try expect("mail o'connor@example.com", "mail o'connor@example.com", options: .init(rules: [.init(trigger: "o'connor", replacement: "editor")]))
    try expect("mail o’connor@example.com", "mail o’connor@example.com", options: .init(rules: [.init(trigger: "o’connor", replacement: "editor")]))
    try expect("edit docker-compose.yml", "edit docker-compose.yml", options: .init(rules: [.init(trigger: "docker-compose", replacement: "Docker Compose")]))
    try expect("open 7-eleven.com", "open 7-eleven.com", options: .init(rules: [.init(trigger: "7-eleven", replacement: "7 Eleven")]))
    try expect("add lodash@4.17.21", "add lodash-es@4.17.21", options: .init(rules: [.init(trigger: "lodash", replacement: "lodash-es")]))
    let whole = TranscriptPolish.Options(rules: [.init(trigger: "owner@example.com", replacement: "other@example.com")])
    try expect("open owner@example.com/notes", "open owner@example.com/notes", options: whole)
    try expect("open owner@example.com.br/notes", "open owner@example.com.br/notes", options: whole)
    try expect("hello new line world", "hello\nworld", options: .init(rules: [.init(trigger: "new line", replacement: "\n", isSnippet: true)]))
    try expect("Um... I think so. Um… yes.", "I think so. yes.", options: .init(removeFillers: true))
    try expect("review this. send it! ready? yes", "Review this. Send it! Ready? Yes", options: capitals)
    try expect(
        "macOS works. iOS works. camelCase stays. snake_case stays. kebab-case stays. -v works. https://example.com/uh. `lower` stays. /tmp/um stays. next",
        "macOS works. iOS works. camelCase stays. snake_case stays. kebab-case stays. -v works. https://example.com/uh. `lower` stays. /tmp/um stays. Next",
        options: capitals
    )

    let longestTerm = String(repeating: "é", count: 64)
    let vocabulary = TranscriptPolish.contextualVocabulary(from: [
        .init(trigger: "one", replacement: "SDK"),
        .init(trigger: "two", replacement: "iOS"),
        .init(trigger: "duplicate", replacement: "SDK"),
        .init(trigger: "disabled", replacement: "skip", enabled: false),
        .init(trigger: "snippet", replacement: "skip me", isSnippet: true),
        .init(trigger: "newline", replacement: "multiple\nlines"),
        .init(trigger: "empty", replacement: ""),
        .init(trigger: "", replacement: "no trigger"),
        .init(trigger: " \t\n", replacement: "blank trigger"),
        .init(trigger: "blank replacement", replacement: " \t"),
        .init(trigger: "limit", replacement: longestTerm),
        .init(trigger: "over limit", replacement: longestTerm + "é"),
    ])
    guard vocabulary == ["SDK", "iOS", longestTerm] else {
        throw TranscriptFixtureError(message: "Unexpected contextual vocabulary: \(vocabulary)")
    }
    print("Transcript polish fixtures passed")
}

private struct TranscriptFixtureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
