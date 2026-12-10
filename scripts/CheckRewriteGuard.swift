import Foundation

extension CheckMacDesktop {
    static func checkRewrite() throws {
        let source = "do not change src/main.swift"
        let cases: [(String, String, [String], Bool)] = [
            (source, "Do not change src/main.swift.", [], true),
            (source, "Do change src/main.swift.", [], false),
            (source, "Do not change src/Main.swift.", [], false),
            ("open https://example.com/a_b", "Open HTTPS://example.com/a_b.", [], false),
            ("use KuroSpeak now", "Use KuroSpeak now.", ["KuroSpeak"], true),
            ("use KuroSpeak now", "Use kurospeak now.", ["KuroSpeak"], false),
            ("call parseJSON first", "Call parsejson first.", [], false),
            ("hello", "   \n", [], false),
            ("hello world how are you", "Hello world, how are you?", [], true),
            ("say hello world.", "Say \"hello world.\"", [], true),
            ("git push --force", "Git push force.", [], false),
            ("git push --force", "Git push ---force.", [], false),
            ("it was -5 degrees", "It was 5 degrees.", [], false),
            ("it was –5 degrees", "It was 5 degrees", [], false),
            ("5%", "5", [], false),
            ("I paid 5", "I paid $5.", [], false),
            ("open main.swift", "Open Main.swift.", [], false),
            ("add #urgent", "Add urgent.", [], false),
            ("use c++ or c", "Use C or c++.", [], false),
            ("git add .", "git add", [], false),
            ("open /tmp/..", "Open /tmp/.", [], false),
            ("git commit -m \"hello world\"", "git commit -m hello world", [], false),
            ("open /tmp/O’Neil.txt", "Open /tmp/O'Neil.txt.", [], false),
            ("open example.com/K", "Open example.com/\u{212A}.", [], false),
            ("do it now", "Do IT now.", [], false),
            ("I met alice at Alice Springs", "I met Alice at alice Springs.", ["Alice"], false),
            ("if ready:\n    run()", "If ready run.", [], false),
            ("hello world", "Hello\nworld.", [], false),
            ("well, I’ll go", "Well, I ll go.", [], false),
            ("please re-sign", "Please re sign.", [], false),
            ("a well-known fix", "A well-known fix.", [], true),
            ("well... maybe", "Well… maybe.", [], true),
            ("wait — really?", "Wait, really?", [], true),
            ("wait—really?", "Wait, really?", [], true),
            ("¿cómo estás?", "¿Cómo estás?", [], true),
            ("i don’t know", "I don't know.", [], true),
            ("git add .", "git add !", [], false),
            ("it was —5 degrees", "It was 5 degrees.", [], false),
            ("echo \"a b\"", "echo \"a\" b\"", [], false),
            ("run `git commit message` now", "Run `git Commit, message` now.", [], false),
            ("open /tmp/..", "Open /tmp/.,", [], false),
            ("call foo();", "Call foo().", [], false),
            ("step 3. done", "Step 3, done.", [], true),
        ]
        for (original, rewritten, vocabulary, expected) in cases {
            try require(
                RewriteGuard.accept(original: original, rewritten: rewritten, customVocabulary: vocabulary) == expected,
                "Unexpected rewrite decision: \(original.debugDescription) -> \(rewritten.debugDescription)"
            )
        }
    }
}
