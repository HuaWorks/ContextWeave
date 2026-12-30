import XCTest
@testable import ContextWeaveCore

final class DSHAnswerEngineTests: XCTestCase {
    private func route(
        name: String = "DeepSeek",
        format: ModelProviderFormat = .openAIChat,
        baseURL: String = "https://api.deepseek.com",
        apiKey: String = "sk-test",
        model: String = "deepseek-chat"
    ) -> AnswerProviderRoute {
        AnswerProviderRoute(
            name: name,
            format: format,
            baseURL: baseURL,
            apiKey: apiKey,
            model: model
        )
    }

    func testDSHAnswerAgentCapabilities() {
        XCTAssertEqual(AnswerAgent.supportedFormats(for: "dsh"), ModelProviderFormat.allCases)
        XCTAssertEqual(AnswerAgent.executableNames(for: "dsh"), ["dsh"])
        XCTAssertFalse(AnswerAgent.supportsLocalLogin("dsh"))
        XCTAssertTrue(AnswerAgent.supportsLocalLogin("claude"))
        XCTAssertTrue(AnswerAgent.supportsLocalLogin("codex"))
        XCTAssertFalse(AnswerAgent.supportsLocalLogin("cursor"))
    }

    func testDSHAnswerArguments() throws {
        let args = try XCTUnwrap(
            AnswerAgent.arguments(for: "dsh", prompt: "为什么？", provider: route())
        )
        XCTAssertEqual(
            args,
            ["--profile", "headless", "--permission-mode", "read-only", "--approval-policy", "never", "为什么？"]
        )
        XCTAssertNil(AnswerAgent.arguments(for: "dsh", prompt: "Q", provider: nil))
    }

    func testChildEnvironmentPutsNodeDirectoryOnMinimalGUIPath() {
        let environment = AnswerAgent.childEnvironment(
            executable: "/Users/example/.nvm/versions/node/v24.15.0/bin/dsh",
            overrides: ["DSH_HOME": "/tmp/dsh", "CONTEXTWEAVE_DSH_ANSWER_KEY": "sk"],
            base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/example"]
        )
        XCTAssertEqual(
            environment["PATH"],
            "/Users/example/.nvm/versions/node/v24.15.0/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        )
        XCTAssertEqual(environment["DSH_HOME"], "/tmp/dsh")
        XCTAssertEqual(environment["CONTEXTWEAVE_DSH_ANSWER_KEY"], "sk")
        XCTAssertEqual(environment["HOME"], "/Users/example")

        // Existing PATH entries are preserved without duplicates.
        let already = AnswerAgent.childEnvironment(
            executable: "/opt/homebrew/bin/dsh",
            overrides: [:],
            base: ["PATH": "/opt/homebrew/bin:/usr/bin:/bin"]
        )
        XCTAssertEqual(already["PATH"], "/opt/homebrew/bin:/usr/bin:/bin")
    }

    func testDSHParseTakesPlainStdout() throws {
        XCTAssertEqual(try AnswerAgent.parse("dsh", stdout: "  final answer\n\n"), "final answer")
        XCTAssertEqual(try AnswerAgent.parse("dsh", stdout: "line 1\nline 2\n"), "line 1\nline 2")
        XCTAssertThrowsError(try AnswerAgent.parse("dsh", stdout: " \n\t"))
    }

    func testDSHProfileIsolatedAndCleanedUp() throws {
        let answers = route()
        let profile = try DSHAnswerProfile.prepare(provider: answers)
        defer { profile.cleanup() }

        let fm = FileManager.default
        let headless = profile.home.appendingPathComponent("profiles/headless")
        for file in ["package.json", "pnpm-workspace.yaml", "cordis.yml", "cordis.patch.yml"] {
            XCTAssertTrue(fm.fileExists(atPath: headless.appendingPathComponent(file).path), file)
        }
        let patch = try String(contentsOf: headless.appendingPathComponent("cordis.patch.yml"), encoding: .utf8)
        XCTAssertTrue(patch.contains("apiKeyEnv: CONTEXTWEAVE_DSH_ANSWER_KEY"))
        XCTAssertTrue(patch.contains("api: openai-completions"))
        XCTAssertTrue(patch.contains("baseURL: \"https://api.deepseek.com\""))
        XCTAssertTrue(patch.contains("id: \"deepseek-chat\""))
        XCTAssertTrue(patch.contains("provider: contextweave"))
        XCTAssertTrue(patch.contains("model: \"deepseek-chat\""))
        XCTAssertEqual(profile.environment["DSH_HOME"], profile.home.path)
        XCTAssertEqual(profile.environment["CONTEXTWEAVE_DSH_ANSWER_KEY"], "sk-test")
        XCTAssertFalse(profile.home.path.hasPrefix(fm.homeDirectoryForCurrentUser.path))

        let home = profile.home
        profile.cleanup()
        XCTAssertFalse(fm.fileExists(atPath: home.path))
    }

    func testDSHWireFormatMappingAndGeminiBaseURL() {
        XCTAssertEqual(DSHAnswerProfile.apiName(for: .openAIChat), "openai-completions")
        XCTAssertEqual(DSHAnswerProfile.apiName(for: .openAIResponses), "openai-responses")
        XCTAssertEqual(DSHAnswerProfile.apiName(for: .anthropic), "anthropic-messages")
        XCTAssertEqual(DSHAnswerProfile.apiName(for: .geminiNative), "google-generative-ai")

        XCTAssertEqual(
            DSHAnswerProfile.baseURL(for: "https://example.org/v1/", format: .openAIChat),
            "https://example.org/v1"
        )
        XCTAssertEqual(
            DSHAnswerProfile.baseURL(for: "https://generativelanguage.googleapis.com", format: .geminiNative),
            "https://generativelanguage.googleapis.com/v1beta"
        )
        XCTAssertEqual(
            DSHAnswerProfile.baseURL(for: "https://generativelanguage.googleapis.com/v1beta/", format: .geminiNative),
            "https://generativelanguage.googleapis.com/v1beta"
        )
    }
}
